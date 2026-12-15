require 'scout'
require 'scout/entity/list'
require 'test/unit'
require 'tmpdir'

module ListProbeEntity
  extend Entity
  annotation :namespace
  annotation :format
  self.format = 'List probe identifier'
  property :probe_context => :single do
    [to_s, namespace, format]
  end
end

class TestFileBackedEntityList < Test::Unit::TestCase
  def setup
    @dir = Dir.mktmpdir('entity-list-test')
  end

  def teardown
    FileUtils.remove_entry @dir
  end

  def path(name)
    File.join(@dir, name + '.tsv')
  end

  def create(name, ids, **options)
    Entity::List.write(path(name), ids, type: 'ListProbeEntity', **options)
  end

  def test_round_trip_and_native_tsv
    list = create('a', %w[c b a b], format: 'List probe identifier', annotations: {namespace: 'human'})
    assert_equal %w[a b c], list.each_id.to_a
    assert_equal 3, list.count
    assert_equal ['b'], list.info(offset: 1, limit: 1)['preview']
    assert_equal 2, list.info(offset: 1, limit: 1)['next_offset']
    assert_equal [['a', 'human', 'List probe identifier'], ['b', 'human', 'List probe identifier'], ['c', 'human', 'List probe identifier']], list.load.probe_context
    assert_equal [['a','b'], ['c']], list.each_batch(2).map { |batch| batch.map(&:to_s) }
    table = TSV.open(list.path, persist: false)
    assert_equal 'List probe identifier', table.key_field
    assert_equal %w[a b c], table.keys.sort
    assert_equal ['Member'], table.fields
  end

  def test_operations_empty_and_identity
    a = create('a', %w[z b a], annotations: {namespace: 'human'})
    b = create('b', %w[b c], annotations: {namespace: 'human'})
    %w[union intersection difference].zip([%w[a b c z], %w[b], %w[a z]]).each do |op, expected|
      r = Entity::List.set_operation(path(op), a, b, op)
      assert_equal expected, r.each_id.to_a
      assert_equal a.metadata, r.metadata
    end
    empty = Entity::List.set_operation(path('empty'), a, a, 'difference')
    assert_equal 0, empty.count
    assert_equal [], empty.load
    assert_equal [], TSV.open(empty.path, persist: false).keys
    other = create('other', %w[b c], annotations: {namespace: 'mouse'})
    assert_raise(ParameterException) { Entity::List.set_operation(path('bad'), a, other, 'union') }
    assert !File.exist?(path('bad'))
    assert_raise(ParameterException) { create('a', %w[replacement]) }
    assert_equal %w[a b z], a.each_id.to_a
  end

  def test_extraction_native_formats_and_missingness
    source = path('source')
    File.write(source, "#: :type=:list\n#List probe identifier\tScore\tControl\nA\t2\t\nB\t0\t1\nC\t-2\t\nD\t\t\n")
    list = Entity::List.from_tsv(path('positive'), source, field: ':key',
      where: [{field: 'Score', op: 'gt', value: 0}, {field: 'Control', op: 'missing'}])
    assert_equal 'ListProbeEntity', list.entity_type
    assert_equal ['A'], list.each_id.to_a
    zero = Entity::List.from_tsv(path('zero'), source, field: ':key', where: [{field: 'Score', op: 'eq', value: '0'}])
    assert_equal ['B'], zero.each_id.to_a
    missing = Entity::List.from_tsv(path('missing'), source, field: ':key', where: [{field: 'Score', op: 'missing'}])
    assert_equal ['D'], missing.each_id.to_a
    File.write(source, "#: :type=:double\n#Group\tList probe identifier\nx\tA|B\nx\tB|C\ny\tD|\n")
    list = Entity::List.from_tsv(path('double'), source, field: 'List probe identifier')
    assert_equal %w[A B C D], list.each_id.to_a
    assert_raise(ParameterException) do
      Entity::List.from_tsv(path('bad'), source, field: 'List probe identifier', where: [{field: 'Group', op: 'present'}])
    end
  end

  def test_rejects_malformed_and_unsafe_names
    %w[../x ListProbeEntity/../x /ListProbeEntity/a ListProbeEntity/a//b].each do |name|
      assert_raise(ParameterException) { Entity::List.address!(name) }
    end
    assert_raise(ParameterException) { create('bad', ["one\ttwo"]) }
    assert_raise(ParameterException) { create('bad', ['x'], annotations: {unregistered: true}) }
    a = create('a', %w[a b])
    File.open(a.path, 'a') { |io| io.puts "a\t1" }
    assert_raise(ParameterException) { a.count }
  end

  def test_large_lazy_members
    # No giant source arrays. External sorting spills to disk when needed.
    a = create('large-a', (1..100_000).lazy.map { |i| 'ID%09d' % i })
    b = create('large-b', (50_001..150_000).lazy.map { |i| 'ID%09d' % i })
    out = Entity::List.set_operation(path('large-intersection'), a, b, 'intersection')
    assert_equal 50_000, out.count
    assert_equal ['ID000050001', 'ID000050002'], out.info(limit: 2)['preview']
  end
end
