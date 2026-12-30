# frozen_string_literal: true

module Reeve
  module Audit
    class Chain
      # Checks the chain and reports every place it no longer holds (specs/002 FR-012–FR-015).
      # @ref specs/002-tamper-evident-ledger/research.md#r6-verification-algorithm [constrained-by]
      #
      # The chain record is read first; its head is where the walk (Walk) stops. After the
      # walk the record is checked against what was found — the genesis against its digest,
      # the head against the last row — and the head is read again. Rows between the two
      # reads are writes that committed during the walk: legitimate, and left for the next
      # run. A row above the second read cannot be legitimate, because reeve commits a row
      # and its head move together, so it is reported. Without that second read, a row
      # forged past the head would never be examined by any run.
      #
      # == What it cannot say
      #
      # A failing digest means the row's content, its position or its predecessor changed;
      # which one is not knowable from the digest, and the report does not guess. Rows
      # written before the chain began are counted, never verified.
      class Verifier
        BATCH_SIZE = 1_000

        RECORD_MISSING = "chained rows exist but the chain record does not"
        UNCHAINED_ROW = "a contract-3+ row outside the chain, written after it started (by clock)"

        # `checkpoints` are Checkpoints read from outside the database, and `from` one of them to
        # walk from instead of the genesis (specs/004; Anchoring).
        def initialize(entry_class:, keyring:, batch_size: BATCH_SIZE, checkpoints: [], from: nil)
          @entry_class = entry_class
          @keyring = keyring
          @batch_size = batch_size
          @anchoring = Anchoring.new(entry_class: entry_class, keyring: keyring,
                                     checkpoints: checkpoints, from: from)
        end

        def call
          return unwalked(:unverifiable, :no_key) if keyring.empty?

          ChainRecord.require_same_database!(entry_class)

          @breaks = []
          record = read_head
          return verify_chain(record) if record&.head_sequence&.positive? || chained_rows?
          return unwalked(:no_chain) unless anchoring.any?

          # A ledger with no chain that checkpoints saw: broken, not "no chain" (FR-013).
          unwalked(checkpoints: anchoring.emptied(record, report: method(:add)))
        end

        private

        attr_reader :entry_class, :keyring, :batch_size, :breaks, :anchoring

        # The epochs are read after the head: every row the walk visits committed, with any
        # epoch it opened, before that read. They are checked against the head read *after*
        # the walk, which is later than they were read, so an epoch opened by a rotation
        # during the run is never mistaken for one placed beyond the head.
        def verify_chain(record)
          epochs = EpochRules.read(keyring: keyring, entry_class: entry_class)
          retention = check_retention(record)
          failed = anchoring.failed_start(record, epochs.records, report: method(:add))
          return unwalked(record: record, checkpoints: failed) if failed

          walk = walk(record, epochs)
          head_at_end = check_around(record, walk, epochs)
          anchored = anchoring.check(record, head_at_end || record, epochs.records,
                                     report: method(:add))

          result(record, head_at_end, walk.last_sequence, epochs,
                 **anchored, retention: retention, awaiting_purge: awaiting_purge)
        end

        # The purges, if any (specs/005): the latest that holds is where the walk starts.
        def check_retention(record)
          records = Retention::Records.read(entry_class: entry_class)
          return nil if records.empty?

          checked = Retention::Check.new(keyring: keyring, report: method(:add))
                                    .call(records, genesis_digest: record&.genesis_digest)
          anchoring.floor = checked.boundary
          checked
        end

        # Rows still at or below the boundary: a purge stopped midway, or a restore (FR-010).
        def awaiting_purge
          floor = anchoring.floor
          floor ? entry_class.where("chain_sequence <= ?", floor.through_sequence).count : 0
        end

        # The chain record, rows past the head, unchained rows and the epochs, each checked
        # against what the walk found; returns the head as read after the walk.
        def check_around(record, walk, epochs)
          check_record(record, walk)
          head_at_end = record && read_head
          check_beyond_head(head_at_end || record)
          check_unchained(record)
          epochs.check!(record, head_at_end || record, report: method(:add))
          head_at_end
        end

        def walk(record, epochs)
          Walk.new(entry_class: entry_class, keyring: keyring, batch_size: batch_size,
                   link: anchoring.link(record), report: method(:add), epochs: epochs,
                   start: anchoring.start).call(record&.head_sequence)
        end

        # A seam as well as a read: the specs wrap it to land a write mid-walk.
        def read_head
          ChainRecord.uncached { ChainRecord.find_by(name: ChainRecord::LEDGER) }
        end

        def check_record(record, walk)
          return add(:chain_record_missing, nil, RECORD_MISSING) if record.nil?

          check_genesis(record)
          head = record.head_sequence
          last_digest = walk.last_sequence.zero? ? record.genesis_digest : walk.last_digest
          return if walk.last_sequence == head && last_digest == record.head_digest

          add(:head_mismatch, head,
              "the head is at #{head}, the last chained row found is #{walk.last_sequence}")
        end

        def check_genesis(record)
          key_id = record.genesis_key_id
          secret = keyring.for(key_id)
          if secret.nil?
            return add(:unknown_key, 0, "the genesis is signed by key #{key_id}", nil, key_id)
          end
          return if Canonical.genesis_digest(secret, record) == record.genesis_digest

          add(:genesis_altered, 0, "the genesis does not match its digest")
        end

        def check_beyond_head(record)
          return if record.nil?

          candidates = entry_class.where("chain_sequence > ?", record.head_sequence)
                                  .order(:chain_sequence).pluck(:chain_sequence)
          return if candidates.empty?

          # Read the head once more, after the search. A row committed between the last read
          # and the search moved the head with it, so the head now covers it; a row above
          # this read cannot have been written by reeve.
          head = read_head&.head_sequence || record.head_sequence
          detail = "numbered past the head (#{Report.number(head)} at the end of the walk); " \
                   "reeve did not write it"
          candidates.select { |sequence| sequence > head }
                    .each { |sequence| add(:beyond_head, sequence, detail) }
        end

        # Contract-3 rows with no digest, beyond the number that already existed when the
        # chain began. Which ones are new is known only by clock, and the
        # detail says so.
        # @ref specs/002-tamper-evident-ledger/research.md#r5-pre-chain-rows-and-rolling-deploys-spec-amended [constrained-by]
        def check_unchained(record)
          return if count_unchained <= (record ? record.pre_chain_unchained_count : 0)

          scope = entry_class.where(UNCHAINED)
          scope = scope.where("occurred_at > ?", record.genesis_at) if record
          scope.order(:occurred_at).pluck(:invocation_id).each do |invocation_id|
            add(:unchained, nil, UNCHAINED_ROW, invocation_id)
          end
        end

        # `epoch` names the key epoch, and `checkpoint` the checkpoint, a break is about when it has
        # no sequence (specs/003, specs/004).
        def add(kind, sequence, detail = nil, invocation_id = nil, key_id = nil, epoch: nil,
                checkpoint: nil, retention: nil)
          found = { kind: kind, sequence: sequence, detail: detail, invocation_id: invocation_id }
          breaks << Verification::Break.new(**found, key_id: key_id, epoch: epoch,
                                                     checkpoint: checkpoint, retention: retention)
        end

        def result(record, head_at_end, last_sequence, epochs, **found)
          Verification.new(
            status: Verification.status_for(breaks), breaks: breaks,
            covered: covered(record, last_sequence), walked_from: anchoring.from, **found,
            epochs: epochs.summaries, before_first_epoch: epochs.before_first_epoch,
            head_at_start: record&.head_sequence, head_at_end: head_at_end&.head_sequence,
            uncovered_now: count_uncovered, uncovered_at_genesis: record&.pre_chain_count,
            unchained_now: count_unchained, unchained_at_genesis: record&.pre_chain_unchained_count
          )
        end

        def covered(record, last_sequence)
          last = record ? record.head_sequence : last_sequence
          first = anchoring.start + 1
          last >= first ? first..last : nil
        end

        # An answer given before any walk: no key to walk with, no chain to walk, or checkpoints
        # whose own breaks say why there was nothing to walk (specs/004). Without a status, the
        # breaks decide it.
        def unwalked(status = nil, reason = nil, record: nil, checkpoints: [])
          Verification.new(status: status || Verification.status_for(breaks), reason: reason,
                           breaks: breaks || [], head_at_start: record&.head_sequence,
                           checkpoints: checkpoints, uncovered_now: count_uncovered,
                           unchained_now: count_unchained)
        end

        def chained_rows?
          entry_class.where.not(chain_sequence: nil).exists?
        end

        def count_uncovered = (@count_uncovered ||= entry_class.where("contract_version < 3").count)

        def count_unchained = (@count_unchained ||= entry_class.where(UNCHAINED).count)
      end
    end
  end
end
