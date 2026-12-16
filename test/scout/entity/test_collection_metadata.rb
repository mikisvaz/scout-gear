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

  def test_type_driven_comparisons_on_scalar_tsvs
    Dir.mktmpdir do |dir|
      %w[list single].each do |shape|
        source = File.join(dir, "#{shape}.tsv")
        File.write(source, "#: :type=:#{shape}\n#Metadata identifier\tScore\nA\t0\nB\t0.0\nC\t-0.0\nD\t0e2\nE\t\nF\t2\nG\t-2\nH\t10\nI\t2.0\nJ\t1\n")
        cases = [
          ['eq', 0, %w[A B C D]],
          ['eq', 0.0, %w[A B C D]],
          ['ne', 0, %w[F G H I J]],
          ['eq', '0', %w[A]],
          ['ne', '0', %w[B C D F G H I J]],
          ['eq', '0.0', %w[B]],
          ['eq', 2, %w[F I]],
          ['ne', 2, %w[A B C D G H J]],
          ['gt', 2, %w[H]],
          ['ge', 2, %w[F H I]],
          ['lt', 2, %w[A B C D G J]],
          ['le', 2, %w[A B C D F G I J]],
          ['eq', '2', %w[F]],
          ['ne', '2', %w[A B C D G H I J]],
          ['gt', '2', %w[I]],
          ['ge', '2', %w[F I]],
          ['lt', '2', %w[A B C D G H J]],
          ['le', '2', %w[A B C D F G H J]]
        ]
        cases.each_with_index do |(op, value, expected), i|
          list = Entity::List.from_tsv(File.join(dir, "#{shape}-#{i}.tsv"), source,
            field: ':key', where: [{field: 'Score', op: op, value: value}])
          assert_equal expected, list.each_id.to_a, "#{shape} #{op} #{value.inspect}"
          assert_equal MetadataEntity.name, list.entity_type
        end
        missing = Entity::List.from_tsv(File.join(dir, "#{shape}-missing.tsv"), source,
          field: ':key', where: [{field: 'Score', op: 'missing'}])
        assert_equal ['E'], missing.each_id.to_a
      end
    end
  end

  def test_comparison_validation_and_missingness
    %w[eq ne gt ge lt le].each do |op|
      [nil, '', true, false, [], {}, Float::INFINITY, Float::NAN].each do |value|
        assert_raise(ParameterException) do
          Entity::List.predicates!([{field: 'Score', op: op, value: value}], %w[ID Score], :list)
        end
      end
      _, _, expected = Entity::List.predicates!([{field: 'Score', op: op, value: 0}], %w[ID Score], :list).first
      %w[NA invalid NaN Infinity].each do |cell|
        assert_raise(ParameterException) { Entity::List.match?(cell, op, expected) }
      end
      [0, '0'].each do |value|
        _, _, expected = Entity::List.predicates!([{field: 'Score', op: op, value: value}], %w[ID Score], :list).first
        assert_equal false, Entity::List.match?(nil, op, expected)
        assert_equal false, Entity::List.match?('', op, expected)
      end
    end
    %w[present missing].each do |op|
      assert_raise(ParameterException) do
        Entity::List.predicates!([{field: 'Score', op: op, value: nil}], %w[ID Score], :list)
      end
    end
  end

  def test_lexical_ordering_of_nonnumeric_fields
    _, op, expected = Entity::List.predicates!([{field: 'Date', op: 'ge', value: '2026-02-01'}], %w[ID Date], :list).first
    assert_equal false, Entity::List.match?('2026-01-31', op, expected)
    assert_equal true, Entity::List.match?('2026-02-01', op, expected)
    assert_equal true, Entity::List.match?('2026-12-01', op, expected)
  end

  def test_explicit_property_description_does_not_change_signature
    assert_equal 'A scientific score', MetadataEntity.property_descriptions[:score]
    assert_equal [], MetadataEntity.properties[:score]
    assert_equal 1, MetadataEntity.setup('x').score
    assert_raise(ParameterException) { MetadataEntity.describe_property(:not_registered, 'bad') }
  end
end
