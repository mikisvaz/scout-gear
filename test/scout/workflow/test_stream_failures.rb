require_relative '../../test_helper'
require 'scout/cmd'
require 'timeout'

class TestStreamFailures < Test::Unit::TestCase
  def test_process_failure_round_trip
    errors = [ProcessFailed.new(41, 'failed command'),
              ConcurrentStreamProcessFailed.new(42, 'exit 23', 'source'),
              CMD::Timeout.new(43, 'sleep 10', 2)]
    errors.each do |original|
      original.set_backtrace(['producer.rb:1'])
      stored = Step.decode_exception(Step.encode_exception(original))
      assert_equal original.class, stored.class
      assert_equal original.message, stored.message
      assert_equal original.backtrace, stored.backtrace
      assert_equal original.pid, stored.pid
      assert_equal original.msg, stored.msg
      assert_equal original.concurrent_stream, stored.concurrent_stream if original.respond_to?(:concurrent_stream)
      assert_equal original.timeout, stored.timeout if original.respond_to?(:timeout)
      assert_equal original.command, stored.command if original.respond_to?(:command)
      legacy = Step.decode_exception(original.to_json)
      assert_equal original.message, legacy.message
      assert_nil legacy.pid
    end
  end

  def test_dependency_failure_on_disk
    leaf = Step.new(tmpdir['leaf']) { CMD.cmd("echo problem >&2; exit 23", pipe: true).join }
    parent = Step.new(tmpdir['parent']) { raise "unexpected execution" }
    parent.dependencies = [leaf]
    error = assert_raise(ConcurrentStreamProcessFailed) { parent.produce }
    [leaf, parent].each do |step|
      saved = Step.new(step.path)
      assert saved.error?
      assert_equal error.message, saved.exception.message
      assert_equal error.pid, saved.exception.pid
      assert_equal error.backtrace, saved.exception.backtrace
    end
  end

  def test_immediate_stream_failure
    Timeout.timeout(10) do
      5.times do |i|
        step = Step.new(tmpdir["failed-#{i}"]) { CMD.cmd('exit 23', pipe: true) }
        step.type = :string
        failure = assert_raise(ConcurrentStreamProcessFailed) do
          step.run(true)
          step.join
        end
        stored = Step.new(step.path)
        assert_equal :error, stored.status.to_sym
        assert_equal failure.message, stored.exception.message
        assert_equal failure.pid, stored.exception.pid
        refute File.exist?(step.path)
      end
    end
  end
end
