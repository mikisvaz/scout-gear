require File.expand_path(__FILE__).sub(%r(/test/.*), '/test/test_helper.rb')
require 'scout/workflow'
require 'tmpdir'

class TestStepSaveAs < Test::Unit::TestCase
  def test_export_preserves_result_metadata_and_dependencies
    Dir.mktmpdir do |dir|
      wf = Module.new do
        extend Workflow
        self.name = 'ExportFixture'
        self.directory = Path.setup(File.join(dir, 'jobs'))
        input :value, :integer
        task :prepare => :integer do |value|
          value * 2
        end
        dep :prepare
        task :analysis => :string do
          Open.write(file('table.tsv'), "#ID\tValue\nx\t#{step(:prepare).load}\n")
          "result=#{step(:prepare).load}"
        end
      end
      job = wf.job(:analysis, 'test', value: 3)
      job.produce
      original_path = job.path.to_s
      original_info = File.binread(job.info_file)
      target = File.join(dir, 'results', 'analysis.txt')
      assert_equal target, job.save_as(target).to_s
      exported = Step.load(target)
      assert_equal File.binread(job.path), File.binread(target)
      assert_equal original_info, File.binread(exported.info_file)
      assert_equal File.binread(job.file('table.tsv')), File.binread(exported.file('table.tsv'))
      assert_equal job.load, exported.load
      assert_equal job.dependencies.map { |d| d.path.to_s }, exported.dependencies.map { |d| d.path.to_s }
      assert_equal original_path, job.path.to_s
      assert_raise(ParameterException) { job.save_as(target) }
      File.open(exported.file('table.tsv'), 'ab') { |io| io.write('changed') }
      assert_not_equal File.binread(job.file('table.tsv')), File.binread(exported.file('table.tsv'))
      assert_equal original_info, File.binread(job.info_file)
      # An auxiliary symlink must not cause implicit traversal outside the job.
      File.symlink(target, job.file('linked.txt'))
      denied = File.join(dir, 'results', 'denied.txt')
      assert_raise(ParameterException) { job.save_as(denied) }
      assert !File.exist?(denied)
      assert !File.exist?(denied + '.info')
    end
  end
end
