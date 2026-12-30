# frozen_string_literal: true

module Reeve
  # Base class for everything reeve raises. Hosts can rescue this one class.
  class Error < StandardError; end

  # Raised when reeve is asked to run with a configuration it cannot honour.
  class ConfigurationError < Error; end

  # Raised when a guarded invocation is denied.
  #
  # The message names the tool, the principal and the rule, because the first question
  # a developer asks is "which rule stopped this, and for whom?" (Constitution VI).
  # It deliberately never names a record: see .out_of_scope.
  class DeniedError < Error
    attr_reader :tool_name, :principal_id, :rule, :detail

    def self.from(decision, tool_name:, principal_id:)
      unless decision.denied?
        raise ArgumentError, "cannot build a DeniedError from an allow decision (#{decision})"
      end

      new(
        tool_name: tool_name,
        principal_id: principal_id,
        rule: decision.rule,
        detail: decision.detail
      )
    end

    # FR-006. Fetching a record outside the principal's scope must be indistinguishable
    # from fetching one that does not exist, so this builder accepts no record at all —
    # there is nothing to leak, by construction rather than by discipline.
    def self.out_of_scope(tool_name:, principal_id:)
      new(
        tool_name: tool_name,
        principal_id: principal_id,
        rule: Decision::OUT_OF_SCOPE_RECORD,
        detail: "the requested record is not within this principal's scope"
      )
    end

    def initialize(tool_name:, principal_id:, rule:, detail: nil)
      @tool_name    = tool_name&.to_s
      @principal_id = principal_id&.to_s
      @rule         = rule.to_s
      @detail       = detail&.to_s
      super(build_message)
    end

    private

    def build_message
      principal = principal_id.nil? ? "no principal" : "principal #{principal_id}"
      base = "reeve denied #{tool_name} for #{principal}: #{rule}"
      detail.nil? ? base : "#{base} (#{detail})"
    end
  end

  # Raised by Inventory#verify! when a registered tool is not protected: routed through
  # reeve with no guard, not routed at all, or declared in the inventory but not registered
  # with the server. The message is the whole report — tool names, classes and exemption
  # reasons, never an argument, a principal or a record.
  class IncompleteInventoryError < Error
    attr_reader :report

    def initialize(report)
      @report = report
      super(report.to_s)
    end
  end

  # Raised when a chained ledger write or a verification has no key to use (specs/002
  # FR-010). On the invocation path the envelope wraps it in AuditWriteError, exactly as it
  # wraps any other ledger failure, so a host rescues one class either way.
  class LedgerKeyError < Error
    def initialize(message = nil)
      super(message || <<~MESSAGE.chomp)
        no ledger key is configured, so the audit ledger cannot be chained. Set one in
        config/initializers/reeve.rb — derived from secret_key_base, it works in every
        environment with no new secret:

          config.ledger_key = Rails.application.key_generator.generate_key("reeve audit ledger", 32)
      MESSAGE
    end
  end

  # Raised when a ledger checkpoint cannot be read (specs/004): a line that is
  # not a checkpoint, or one in a format this version does not know. Not a break — it says
  # nothing about the ledger — but never skipped either: a store whose lines do not read
  # cannot be counted as anchoring anything. `position` is the line's place in its list,
  # from 1, so the operator can find it; the line itself is not repeated.
  # @ref specs/004-ledger-anchoring/research.md#r5--malformed-checkpoints [constrained-by]
  class CheckpointError < Error
    attr_reader :position

    def initialize(reason, position: nil)
      @position = position
      where = position ? "checkpoint #{position}" : "a checkpoint"
      super("#{where} cannot be read: #{reason}")
    end
  end

  # Raised when the ledger write fails and audit_failure_mode is :fail (FR-012).
  #
  # It carries a rule like any other denial, because the failure is not recorded anywhere
  # else: the ledger is the thing that failed, so there is no row to read afterwards. The
  # exception is the only artifact, and a host matching on rules can match on this one.
  class AuditWriteError < Error
    attr_reader :invocation_id, :original_error, :rule

    # `during` is whatever the invocation was already raising when the ledger write
    # failed — usually a DeniedError, sometimes the tool's own exception. It is carried
    # rather than discarded: the audit failure must win, because a call that cannot be
    # recorded is a failed call, but the developer still needs to see what the call was
    # doing at the time.
    attr_reader :during

    def initialize(invocation_id:, cause: nil, during: nil)
      @invocation_id  = invocation_id&.to_s
      @original_error = cause
      @during         = during
      @rule           = Decision::AUDIT_WRITE_FAILED
      message = "reeve could not record invocation #{@invocation_id}"
      message = "#{message}: #{cause.message}" if cause
      if during
        message = "#{message} (while the invocation was already failing with " \
                  "#{during.class}: #{during.message})"
      end
      super(message)
    end
  end
end
