require 'rails_helper'
require 'timeout'

RSpec.describe 'Clan password reset concurrency', type: :model do
  self.use_transactional_tests = false

  it 'does not let a blocked legacy authentication overwrite a completed reset' do
    skip 'requires PostgreSQL row locking' unless ActiveRecord::Base.connection.adapter_name == 'PostgreSQL'

    clan = Clan.create!(name: 'Concurrent Recovery Clan', pass: Digest::MD5.hexdigest('old-password'))
    token = clan.issue_password_reset!
    started = Queue.new
    worker = nil

    begin
      clan.with_lock do
        worker = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            stale_clan = Clan.find(clan.id)
            started << connection.select_value('SELECT pg_backend_pid()')
            stale_clan.authenticate_pass('old-password')
          end
        end

        worker_pid = Timeout.timeout(10) { started.pop }
        Timeout.timeout(10) do
          loop do
            blocked = ActiveRecord::Base.connection.select_value(
              "SELECT cardinality(pg_blocking_pids(#{Integer(worker_pid)})) > 0"
            )
            break if blocked
            sleep 0.02
          end
        end

        expect(clan.reset_password(token: token, password: 'replacement-password',
          password_confirmation: 'replacement-password')).to be(true)
      end

      expect(worker.value).to be(false)
      expect(clan.reload.authenticate_pass('replacement-password')).to eq(clan)
      expect(clan.authenticate_pass('old-password')).to be(false)
    ensure
      worker&.join
      Clan.where(id: clan.id).delete_all
    end
  end
end
