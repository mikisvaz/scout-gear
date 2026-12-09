require File.expand_path(__FILE__).sub(%r(/test/.*), '/test/test_helper.rb')
require 'scout/tsv'
require 'stringio'
require 'tmpdir'
require 'zlib'

class TestTSVSourceType < Test::Unit::TestCase
  def source(text)
    StringIO.new(text)
  end

  def test_valid_single_conversion_is_not_source_reinterpretation
    text = "#: :type=:single\n#Gene\tScore\nTP53\t7.2\n"
    {:single => '7.2', :list => ['7.2'], :flat => ['7.2'], :double => [['7.2']]}.each do |type, value|
      table = TSV.open(source(text), type: type, persist: false)
      assert_equal type, table.type
      assert_equal value, table['TP53']
    end
  end

  def test_override_wrong_source_type_before_parsing
    text = "#: :type=:single\n#Sample\tGene\tScore\nS1\tTP53\t7.2\n"
    # Ordinary conversion preserves the declared interpretation.
    converted = TSV.open(source(text), type: :list, persist: false)
    assert_equal ['TP53'], converted['S1']

    table = TSV.open(source(text), source_type: :list, persist: false)
    assert_equal :list, table.type
    assert_equal %w[Gene Score], table.fields
    assert_equal %w[TP53 7.2], table['S1']

    table = TSV.open(source(text), source_type: 'list', type: :double, persist: false)
    assert_equal :double, table.type
    assert_equal [['TP53'], ['7.2']], table['S1']
  end

  def test_list_literal_pipe_and_double_source_are_distinct
    text = "#: :type=:list\n#Gene\tNote\nTP53\tfirst|second\n"
    converted = TSV.open(source(text), type: :double, persist: false)
    interpreted = TSV.open(source(text), source_type: :double, persist: false)
    assert_equal [['first|second']], converted['TP53']
    assert_equal [['first', 'second']], interpreted['TP53']
  end

  def test_parser_input_keeps_explicit_options_without_mutating_source_metadata
    text = "#: :type=:single\n#Sample\tGene\tScore\nS1\tTP53\t7.2\n"
    parser = TSV::Parser.new(source(text))
    table = TSV.open(parser, source_type: :list, type: :double, persist: false)
    assert_equal :double, table.type
    assert_equal [['TP53'], ['7.2']], table['S1']
    assert_equal :single, parser.source_options[:type]
    assert_equal :single, parser.type

    parser = TSV::Parser.new(source(text))
    table = TSV.open(parser, source_type: :list, persist: false)
    assert_equal :list, table.type
    assert_equal %w[TP53 7.2], table['S1']
  end

  def test_source_override_drives_field_selection_even_for_declared_flat
    text = "#: :type=:flat\n#Sample\tGene\tScore\nS1\tTP53\t7.2\n"
    table = TSV.open(source(text), source_type: :list, fields: ['Score'], type: :single, persist: false)
    assert_equal :single, table.type
    assert_equal ['Score'], table.fields
    assert_equal '7.2', table['S1']
  end

  def test_invalid_effective_types_raise_even_without_records
    invalid = "#: :type=:single :cast=:to_f\n#ID\tScore\nA\t1\n"
    error = assert_raise(ParameterException) { TSV.open(source(invalid), persist: false) }
    assert_match(/Invalid TSV .* type/, error.message)
    assert_match(/Separate #: metadata options/, error.message)
    assert_raise(ParameterException) { TSV.open(source(invalid), type: :list, persist: false) }

    good = "#: :type=:list\n#ID\tScore\n"
    assert_raise(ParameterException) { TSV.open(source(good), type: :unknown, persist: false) }
    assert_raise(ParameterException) { TSV.open(source(good), source_type: :unknown, persist: false) }
    assert_raise(ParameterException) { TSV.open(source(good), type: false, persist: false) }
    assert_raise(ParameterException) { TSV.open(source("#: :type=42\n#ID\tScore\n"), persist: false) }
    assert_raise(ParameterException) { TSV.open(source("#: :type=false\n#ID\tScore\n"), persist: false) }
    assert_raise(ParameterException) { TSV.parse_line("A\t1", type: :unknown) }
  end

  def test_explicit_source_override_can_replace_an_invalid_type
    text = "#: :type=:unknown\n#ID\tScore\nA\t1\n"
    table = TSV.open(source(text), source_type: :list, persist: false)
    assert_equal :list, table.type
    assert_equal ['1'], table['A']
  end

  def test_canonical_options_keep_spaces_inside_values
    text = "#: :type=:single#:cast=:to_f#:namespace=My Scientific Project\n#ID\tScore\nA\t1.5\n"
    table = TSV.open(source(text), persist: false)
    assert_equal :single, table.type
    assert_equal :to_f, table.cast
    assert_equal 'My Scientific Project', table.namespace
    assert_equal 1.5, table['A']
  end

  def test_raw_traversal_modes_remain_available
    [:array, :line, :matrix].each do |type|
      values = []
      TSV.parse_stream(source("A\t1\n"), type: type, fix: false) { |row| values << row }
      assert_equal(type == :matrix ? [['A', '1']] : ["A\t1"], values)
    end
  end

  def test_gzip_uses_native_open_and_header_inspection
    Dir.mktmpdir('scout-tsv-source-type') do |dir|
      file = File.join(dir, 'table.tsv.gz')
      Zlib::GzipWriter.open(file) do |gzip|
        gzip.write("#: :type=:single\n#ID\tGene\tScore\nA\tTP53\t1\n")
      end
      before = File.binread(file)
      header = TSV.parse_header(file)
      assert_equal :single, header[:options][:type]
      assert_equal %w[Gene Score], header[:fields]
      table = TSV.open(file, source_type: :list, persist: false)
      assert_equal ['TP53', '1'], table['A']
      assert_equal before, File.binread(file)
    end
  end
end
