require File.expand_path(__FILE__).sub(%r(/test/.*), '/test/test_helper.rb')
require 'scout/entity/list'
require 'tmpdir'

class TestCollectionMetadata < Test::Unit::TestCase
  module MetadataEntity
    extend Entity
    annotation :format
    self.format = 'Metadata identifier'
    property :score do
      1
    end
    describe_property :score, 'A scientific score'
  end

  def test_map_identity_with_native_cast_preamble
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'map.tsv')
      meta = Entity::List.identity(MetadataEntity.name, format: 'Metadata identifier')
      File.write(path, "#: :cast=:to_f#:type=:list\n" + Entity::List::MAP_METADATA + JSON.generate(meta) + "\n#Metadata identifier\tScore\nA\t1\nB\t\n")
      assert_equal meta, Entity::List.tsv_identity(path, kind: :map)
      assert_nil Entity::List.tsv_identity(path, kind: :list)
      list = Entity::List.from_tsv(File.join(dir, 'list.tsv'), path, field: ':key',
        where: [{'field' => 'Score', 'op' => 'gt', 'value' => 0}])
      assert_equal meta, list.metadata
      assert_equal ['A'], list.each_id.to_a
    end
  end

  def test_predicate_errors_report_actual_keys
    e = assert_raise(ParameterException) do
      Entity::List.predicates!([{'field' => 'Score', 'op' => 'gt', 'values' => [0]}], %w[ID Score], :list)
    end
    assert_match(/values/, e.message)
    assert_match(/Allowed keys: field, op, value/, e.message)
  end

  def test_explicit_property_description_does_not_change_signature
    assert_equal 'A scientific score', MetadataEntity.property_descriptions[:score]
    assert_equal [], MetadataEntity.properties[:score]
    assert_equal 1, MetadataEntity.setup('x').score
    assert_raise(ParameterException) { MetadataEntity.describe_property(:not_registered, 'bad') }
  end
end
