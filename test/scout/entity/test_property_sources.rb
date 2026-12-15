require File.expand_path(__FILE__).sub(%r(/test/.*), '/test/test_helper.rb')
require 'scout/entity'
require 'scout/workflow/entity'

class TestEntityPropertySources < Test::Unit::TestCase
  module SourceFixture
    extend EntityWorkflow
    property :inline do |factor = 2|
      factor
    end
    entity_task scored: :string do
      entity.to_s
    end
  end

  def test_inline_block_location_and_signature
    file, line = SourceFixture.property_sources[:inline]
    assert_equal File.expand_path(__FILE__), file
    assert_match(/property :inline/, File.readlines(file)[line - 1])
    assert_equal [[:opt, :factor]], SourceFixture.properties[:inline]
    assert_equal 2, SourceFixture.setup('id').inline
  end

  def test_task_backed_property_points_to_scientific_body
    %w[scored scored_job].each do |property|
      key = SourceFixture.properties.keys.find { |name| name.to_s == property }
      assert_not_nil key
      file, line = SourceFixture.property_sources[key]
      assert_equal File.expand_path(__FILE__), file
      assert_match(/entity_task scored:/, File.readlines(file)[line - 1])
    end
  end
end
