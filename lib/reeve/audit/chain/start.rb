# frozen_string_literal: true

module Reeve
  module Audit
    class Chain
      # Starts the chain if it has not started, and tries again if MySQL kills this writer as
      # deadlocked: when a writer that was starting the chain rolls back, those waiting behind
      # it can deadlock over the gap it leaves (specs/002 research R3). The loser had written
      # nothing.
      #
      # Inside a transaction the host opened there is no second try: the deadlock rolled that
      # back too, and only the host can redo it.
      class Start
        ATTEMPTS = 3

        def initialize(entry_class:)
          @entry_class = entry_class
        end

        # Each try checks out its own connection, and looks for the host's transaction before
        # it starts, because Rails 7.0 discards a connection that deadlocked.
        def call(signer)
          attempts ||= 0
          host_transaction = false
          entry_class.connection_pool.with_connection do |connection|
            host_transaction = connection.transaction_open?
            Head.new(connection: connection, entry_class: entry_class).start!(signer)
          end
        rescue ActiveRecord::Deadlocked
          raise if host_transaction || (attempts += 1) >= ATTEMPTS

          retry
        end

        private

        attr_reader :entry_class
      end
    end
  end
end
