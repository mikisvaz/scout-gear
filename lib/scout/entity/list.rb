require 'scout/entity'
require 'scout/tsv'
require 'scout/exceptions'
require 'json'
require 'digest'
require 'fileutils'
require 'tmpdir'
require 'open3'

module Entity
  # A homogeneous, file-backed set of entities. The file is an ordinary
  # scalar Scout TSV with one member per key. A comment before the column
  # header carries the collection's identity. No Ruby object is deserialized.
  # The Ruby API takes explicit local paths; callers own access authorization.
  class List
    PREAMBLE = "#: :type=:list\n".freeze
    METADATA = '# entity-list: '.freeze
    MAP_METADATA = '# entity-map: '.freeze
    OPERATIONS = %w[union intersection difference].freeze
    NAME = /\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/
    TYPE = /\A[A-Z][A-Za-z0-9_]*(?:::[A-Z][A-Za-z0-9_]*)*\z/

    attr_reader :path, :metadata

    def self.entity_module(type)
      mod = Entity::MODULES.uniq.find { |m| m.name == type.to_s }
      raise ParameterException, "Unknown registered entity type #{type.inspect}" unless mod && Entity === mod
      mod
    end

    def self.address!(address)
      type, *parts = address.to_s.split('/', -1)
      unless type && TYPE.match?(type) && parts.any? && parts.all? { |p| NAME.match?(p) }
        raise ParameterException, 'Expected qualified EntityType/name (safe path components)'
      end
      [type, parts.join('/')]
    end

    def self.path(root, address)
      type, name = address!(address)
      File.join(root.to_s, type, name + '.tsv')
    end

    # Identity-affecting annotations are homogeneous across this list. The
    # collection has set semantics, not an ordered/ranked vector semantics.
    def self.identity(type, format: nil, annotations: {})
      mod = entity_module(type)
      raise ParameterException, 'annotations must be an object' unless Hash === annotations
      annotations = annotations.transform_keys(&:to_s).reject { |_, v| v.nil? }
      format = (format || annotations['format'] || mod.name).to_s
      unless !format.empty? && !format.match?(/[\r\n\t\x00]/) && !format.start_with?('#')
        raise ParameterException, 'Invalid entity identifier format'
      end
      registered = Entity.formats[format]
      if registered && registered != mod && format == mod.name
        raise ParameterException, "Ambiguous format #{format.inspect} for #{mod.name}"
      end
      allowed = mod.annotations.map(&:to_s)
      unknown = annotations.keys - allowed
      raise ParameterException, "Unknown #{type} annotations: #{unknown.join(', ')}" unless unknown.empty?
      unless annotations.values.all? { |v| String === v || Integer === v || (Float === v && v.finite?) || v == true || v == false }
        raise ParameterException, 'List annotations must be scalar JSON values'
      end
      if annotations['format'] && annotations['format'].to_s != format
        raise ParameterException, 'Conflicting identifier formats'
      end
      annotations['format'] = format if allowed.include?('format')
      { 'entity_type' => mod.name, 'format' => format, 'annotations' => annotations.sort.to_h }
    end

    def self.identifier!(id)
      unless String === id && !id.empty? && id.valid_encoding? && !id.start_with?('#') && !id.match?(/[\r\n\t\x00]/)
        raise ParameterException, "Invalid entity identifier #{id.inspect[0, 100]}"
      end
      id
    end

    def self.header(meta)
      PREAMBLE + METADATA + JSON.generate(meta) + "\n##{meta.fetch('format')}\tMember\n"
    end

    def initialize(path)
      @path = path.to_s
      File.open(@path, 'r:UTF-8') do |io|
        raise ParameterException, "Not an entity-list TSV: #{@path}" unless io.gets == PREAMBLE
        line = io.gets
        raise ParameterException, 'Missing entity-list identity' unless line && line.start_with?(METADATA)
        meta = JSON.parse(line.delete_prefix(METADATA))
        unless Hash === meta && meta.keys.sort == %w[annotations entity_type format]
          raise ParameterException, 'Invalid entity-list identity'
        end
        @metadata = self.class.identity(meta.fetch('entity_type'), format: meta.fetch('format'), annotations: meta.fetch('annotations'))
        field_header = io.gets
        raise ParameterException, 'Entity-list header does not match identity' unless field_header == "##{@metadata.fetch('format')}\tMember\n"
        @header = PREAMBLE + line + field_header
      end
    rescue JSON::ParserError => e
      raise ParameterException, "Invalid entity-list metadata: #{e.message}"
    end

    def entity_type
      metadata.fetch('entity_type')
    end

    def format
      metadata.fetch('format')
    end

    def annotations
      metadata.fetch('annotations').transform_keys(&:to_sym)
    end

    def each_id
      return enum_for(__method__) unless block_given?
      File.open(path, 'r:UTF-8') do |io|
        expected = @header
        raise ParameterException, 'Entity-list identity changed' unless io.read(expected.bytesize)&.b == expected.b
        # IO#read with a length uses binary encoding; compare bytes explicitly.
        previous = nil
        io.each_line do |line|
          id, member, extra = line.chomp.split("\t", -1)
          self.class.identifier!(id)
          unless member == '1' && extra.nil? && (!previous || previous.b < id.b)
            raise ParameterException, "Malformed or non-unique/sorted entity list #{path}"
          end
          yield id
          previous = id.dup
        end
      end
      self
    end

    def count
      each_id.count
    end

    def digest
      Digest::SHA256.file(path).hexdigest
    end

    def info(offset: 0, limit: 20)
      unless Integer === offset && offset >= 0 && Integer === limit && limit >= 0 && limit <= 500
        raise ParameterException, 'offset must be nonnegative and limit between 0 and 500'
      end
      preview = []
      n = 0
      each_id do |id|
        preview << id if n >= offset && preview.length < limit
        n += 1
      end
      metadata.merge('count' => n, 'preview' => preview, 'offset' => offset,
                     'next_offset' => (offset + limit < n && limit > 0 ? offset + limit : nil))
    end

    def each_batch(size = 1000, &block)
      raise ParameterException, 'Batch size must be positive' unless Integer === size && size > 0
      return enum_for(__method__, size) unless block
      each_id.each_slice(size) { |ids| block.call(annotate(ids)) }
    end

    def annotate(ids)
      mod = self.class.entity_module(entity_type)
      annotations.empty? ? mod.setup(ids) : mod.setup(ids, annotations)
    end

    # Explicitly materialize a native annotated Array when a scientific
    # property requires a whole collection. Set operations never call this.
    def load
      annotate(each_id.to_a)
    end

    # Publish a new name only after the complete file has been produced.
    # The temporary file is on the same filesystem; link is exclusive and
    # never overwrites an existing destination (including a dangling symlink).
    def self.publish(path, replace: false)
      path = path.to_s
      FileUtils.mkdir_p(File.dirname(path))
      Dir.mktmpdir('.entity-list-', File.dirname(path)) do |dir|
        candidate = File.join(dir, 'product')
        yield candidate
        if replace
          File.rename(candidate, path)
        else
          begin
            File.link(candidate, path)
          rescue Errno::EEXIST
            raise ParameterException, "Destination already exists: #{path}"
          end
        end
      end
      path
    end

    # External bytewise sort gives unique, deterministic membership without
    # accumulating identifiers in Ruby memory. GNU sort uses bounded working
    # memory and temporary spill files in the destination filesystem.
    def self.write(path, ids, type:, format: nil, annotations: {}, sorted: false, replace: false)
      meta = identity(type, format: format, annotations: annotations)
      publish(path, replace: replace) do |candidate|
        if sorted
          File.open(candidate, 'w:UTF-8') do |out|
            out.write(header(meta))
            previous = nil
            ids.each do |id|
              identifier!(id)
              raise ParameterException, 'Expected sorted unique identifiers' if previous && previous.b >= id.b
              out.write(id + "\t1\n")
              previous = id.dup
            end
          end
        else
          raw = candidate + '.raw'
          ordered = candidate + '.sorted'
          File.open(raw, 'w:UTF-8') { |io| ids.each { |id| io.puts(identifier!(id)) } }
          _stdout, stderr, status = Open3.capture3({'LC_ALL' => 'C'}, 'sort', '-u', '-S', '16M', '-T', File.dirname(candidate), '-o', ordered, raw)
          raise ScoutException, "Entity-list sort failed: #{stderr}" unless status.success?
          File.open(candidate, 'w:UTF-8') do |out|
            out.write(header(meta))
            File.foreach(ordered, encoding: 'UTF-8') { |line| out.write(line.chomp + "\t1\n") }
          end
        end
      end
      new(path)
    end

    def self.set_operation(path, left, right, operation, replace: false)
      raise ParameterException, "Unknown set operation #{operation.inspect}" unless OPERATIONS.include?(operation.to_s)
      unless left.metadata == right.metadata
        raise ParameterException, "Incompatible entity identities: left=#{JSON.generate(left.metadata)}, " \
          "right=#{JSON.generate(right.metadata)}. Translate explicitly before combining lists"
      end
      members = Enumerator.new do |out|
        a, b = left.each_id, right.each_id
        take = lambda do |stream|
          begin
            stream.next
          rescue StopIteration
            nil
          end
        end
        # Avoid rescuing unrelated parsing failures in the iterator.
        x = take.call(a)
        y = take.call(b)
        until x.nil? && y.nil?
          if x && y && x == y
            out << x unless operation.to_s == 'difference'
            x, y = take.call(a), take.call(b)
          elsif y.nil? || (x && x.b < y.b)
            out << x unless operation.to_s == 'intersection'
            x = take.call(a)
          else
            out << y if operation.to_s == 'union'
            y = take.call(b)
          end
        end
      end
      write(path, members, type: left.entity_type, format: left.format, annotations: left.annotations,
            sorted: true, replace: replace)
    end

    # Read the identity comment of an ordinary typed list or map. A map can
    # have any valid native TSV preamble (cast, namespace, type, etc.). The
    # list file itself still has its stricter canonical format in #initialize.
    # The caller is responsible for matching the identity to the key field.
    def self.tsv_identity(source, kind: nil)
      prefixes = case kind
                 when nil then [METADATA, MAP_METADATA]
                 when :list then [METADATA]
                 when :map then [MAP_METADATA]
                 else raise ParameterException, "Unknown entity collection kind #{kind.inspect}"
                 end
      Open.open(source) do |io|
        preamble = io.gets
        comment = io.gets
        prefix = prefixes.find { |p| comment && comment.start_with?(p) }
        next unless preamble && preamble.start_with?('#:') && prefix
        meta = JSON.parse(comment.delete_prefix(prefix))
        unless Hash === meta && meta.keys.sort == %w[annotations entity_type format]
          raise ParameterException, 'Invalid stored entity identity'
        end
        identity(meta.fetch('entity_type'), format: meta.fetch('format'), annotations: meta.fetch('annotations'))
      end
    rescue JSON::ParserError, KeyError => e
      raise ParameterException, "Invalid stored entity identity: #{e.message}"
    end

    # Extract observed identifiers from a native, header-marked TSV. This is
    # a streaming scan of physical records, NOT a materialized last-wins TSV.
    # Double fields contribute every nonempty value; flat fields cannot be
    # addressed by name. Predicates are ANDed, scalar-only, and never coerce
    # missing or non-numeric cells to zero. No eval or user-supplied Ruby.
    def self.from_tsv(path, source, field:, type: nil, format: nil, annotations: {}, where: [], source_type: nil, replace: false)
      stored_identity = tsv_identity(source)
      Open.open(source) do |io|
        opts, key, fields, first = TSV.parse_header(io)
        raise ParameterException, 'Expected a header-marked Scout TSV' unless key && fields
        names = [key] + fields
        raise ParameterException, 'Duplicate TSV field names' unless names.uniq == names
        field = key if field.nil? || field == ':key'
        pos = names.index(field)
        raise ParameterException, "Unknown TSV field #{field.inspect}" unless pos
        shape = TSV.validate_parse_type(source_type || opts[:type] || :double, source: true)
        if (shape == :flat && pos > 0) || (shape == :single && fields.length != 1)
          raise ParameterException, 'Ambiguous named fields for flat/single source; choose a valid source_type explicitly'
        end
        if pos.zero? && stored_identity
          unless stored_identity['format'] == field && (!type || type == stored_identity['entity_type']) && (!format || format == field)
            raise ParameterException, 'Requested key interpretation conflicts with stored entity identity'
          end
          type ||= stored_identity['entity_type']
          declared = stored_identity['annotations']
          annotations = annotations.transform_keys(&:to_s)
          annotations.each do |k, v|
            raise ParameterException, "Conflicting annotation #{k}" if declared.key?(k) && declared[k] != v
          end
          annotations = declared.merge(annotations)
        end
        mod = Entity.formats[field]
        type ||= mod && mod.name
        raise ParameterException, "No entity format registered for #{field.inspect}; specify entity type" unless type
        format ||= field
        annotations = annotations.transform_keys(&:to_s)
        if opts[:namespace] && entity_module(type).annotations.map(&:to_s).include?('namespace')
          if annotations.key?('namespace') && annotations['namespace'].to_s != opts[:namespace].to_s
            raise ParameterException, 'Explicit namespace disagrees with TSV namespace'
          end
          annotations['namespace'] ||= opts[:namespace]
        end
        predicates = predicates!(where, names, shape)
        members = Enumerator.new do |out|
          line = first
          while line
            line = line.chomp
            unless line.empty?
              physical = line.split(opts[:sep] || "\t", -1)
              raise ParameterException, 'TSV row wider than its header' if physical.length > names.length && shape != :flat
              k, values = TSV.parse_line(line, type: shape, sep: opts[:sep] || "\t", sep2: opts[:sep2] || '|')
              row = [k] + (shape == :single ? [values] : values)
              if predicates.all? { |index, op, expected| match?(row[index], op, expected) }
                Array(row[pos]).each { |id| out << id unless id.nil? || id.empty? }
              end
            end
            line = io.gets
          end
        end
        return write(path, members, type: type, format: format, annotations: annotations, replace: replace)
      end
    rescue JSON::ParserError, KeyError => e
      raise ParameterException, "Invalid stored entity identity: #{e.message}"
    end

    def self.predicates!(where, names, shape)
      raise ParameterException, 'where must be an array of predicates' unless Array === where
      if where.any? && ![:list, :single].include?(shape)
        raise ParameterException, 'Predicates currently require scalar TSV fields (list or single)'
      end
      where.each_with_index.map do |p, i|
        raise ParameterException, "where[#{i}] must be an object with field and op" unless Hash === p
        p = p.transform_keys(&:to_s)
        unknown = p.keys - %w[field op value]
        unless unknown.empty?
          raise ParameterException, "where[#{i}] unknown predicate keys: #{unknown.map(&:inspect).join(', ')}. " \
            'Allowed keys: field, op, value. Example: {"field":"Score","op":"gt","value":0}'
        end
        index = names.index(p['field'])
        op = p['op']
        raise ParameterException, "where[#{i}] unknown predicate field #{p['field'].inspect}; fields: #{names.inspect}" unless index
        unless %w[present missing eq ne gt ge lt le].include?(op)
          raise ParameterException, "where[#{i}] unknown predicate operation #{op.inspect}; use present, missing, eq, ne, gt, ge, lt or le"
        end
        expected = p['value']
        if %w[eq ne gt ge lt le].include?(op)
          if Integer === expected || Float === expected
            expected = numeric!(expected)
          elsif !(String === expected && !expected.empty?)
            raise ParameterException, "where[#{i}] #{op} needs a finite number (numeric comparison) or nonempty string (text comparison)"
          end
        elsif p.key?('value')
          raise ParameterException, 'present/missing do not take a value'
        end
        [index, op, expected]
      end
    end

    def self.numeric!(value)
      n = Float(value)
      raise ArgumentError unless n.finite?
      n
    rescue ArgumentError, TypeError
      raise ParameterException, "Expected finite numeric value, got #{value.inspect}"
    end

    def self.match?(value, op, expected)
      missing = value.nil? || value == ''
      return !missing if op == 'present'
      return missing if op == 'missing'
      return false if missing
      # The threshold type selects the comparison domain for every operator.
      # Scalar TSV extraction supplies the original, uncast cell text.
      value = numeric!(value) if Numeric === expected
      case op
      when 'eq' then value == expected
      when 'ne' then value != expected
      when 'gt' then value > expected
      when 'ge' then value >= expected
      when 'lt' then value < expected
      when 'le' then value <= expected
      end
    end
  end
end
