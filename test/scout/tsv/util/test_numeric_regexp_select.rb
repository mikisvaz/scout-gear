require File.expand_path(__FILE__).sub(%r(/test/.*), '/test/test_helper.rb')
require 'scout/tsv'

class TestNumericRegexpSelect < Test::Unit::TestCase
  def test_cast_table_regex_selection
    table = TSV.open("#: :type=:list#:cast=:to_f\n#ID\tScore\tOther\nnegative\t-2.5\t1\npositive\t2\t-3\nzero\t0\t0\nmissing\t\t\n")
    assert_equal %w[negative positive], table.select(/^-/).keys.sort
    assert_equal ['negative'], table.select({'Score' => /^-/}).keys
    assert_equal %w[missing positive zero], table.select({'Score' => /^-/}, true).keys.sort
    assert_equal [], table.select({'Score' => /^$/}).keys
    assert_equal(-2.5, table['negative']['Score'])
    assert_nil table['missing']['Score']
  end

  def test_scalar_and_multivalued_tables
    scalar = TSV.setup({'a' => -2.0, 'b' => 0.0, 'c' => nil},
                       key_field: 'ID', fields: ['Score'], type: :single)
    assert_equal ['a'], scalar.select(/^-/).keys
    assert_equal ['a'], scalar.select({'Score' => /^-/}).keys
    double = TSV.setup({'a' => [[1.0, -2.0]], 'b' => [[0.0, nil]]},
                       key_field: 'ID', fields: ['Score'], type: :double)
    assert_equal ['a'], double.select({'Score' => /^-/}).keys
    assert_equal ['a'], double.select(/^-/).keys
  end

  def test_row_selector_preserves_string_and_missing_semantics
    assert TSV.select('a', [-1.0, nil], /^-/)
    refute TSV.select('a', [0.0, nil], /^-/)
    refute TSV.select('a', [nil], /^$/)
    assert TSV.select('a', [''], /^$/)
    assert TSV.select('a', ['text'], /text/)
    assert TSV.select('a', [-1.0, 3.0], {'Score' => /^-/}, fields: %w[Score Other])
  end
end
