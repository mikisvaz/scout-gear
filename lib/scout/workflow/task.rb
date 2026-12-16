require 'scout/annotation'
require 'scout/named_array'
require_relative 'step'
require_relative 'task/inputs'
require_relative 'task/dependencies'
require_relative 'task/info'

module Task
  extend Annotation
  annotation :name, :type, :inputs, :deps, :directory, :description, :returns, :extension, :workflow

  DEFAULT_NAME = "Default"

  class << self
    attr_accessor :default_directory

    def default_directory
      @default_directory ||= Path.setup('var/jobs/Task')
    end
  end

  def inputs
    @inputs ||= []
  end

  def directory
    @directory ||= Task.default_directory
  end

  def exec_on(binding = self, *inputs)
    binding.instance_exec(*inputs, &self)
  end

  # Live callers may request a fresh Step without changing its job identity.
  # The memory cache is content-addressed and can retain an earlier filename.
  def job(id = nil, provided_inputs = nil, memoize = true)

    if Hash === provided_inputs
      IndiferentHash.setup provided_inputs
      memory_inputs = provided_inputs.values_at *self.recursive_inputs.collect{|t| t.first }.uniq
      memory_inputs += provided_inputs.select{|k,v| k.to_s.include?("#") }.collect{|p| p * "=" }
      memory_inputs << provided_inputs[:load_inputs]
    else
      memory_inputs = provided_inputs
    end

    memory_inputs = nil if Array === memory_inputs && memory_inputs.compact.empty?
    memory_inputs = nil if Hash === memory_inputs && memory_inputs.empty?
    build = proc do

      #{{{ Provided inputs and ID
      provided_inputs, id = id, nil if (provided_inputs.nil? || provided_inputs.empty?) && (Hash === id || Array === id)
      provided_inputs = {} if provided_inputs.nil?
      IndiferentHash.setup(provided_inputs) if Hash === provided_inputs

      provided_inputs = load_inputs(provided_inputs.delete(:load_inputs)).merge(provided_inputs) if Hash === provided_inputs && provided_inputs[:load_inputs]

      provided_input_names = case provided_inputs
                             when nil
                               []
                             when Array
                               inputs.collect{|name,*| name }[0..provided_inputs.length]
                             when Hash
                               provided_inputs.keys.collect{|k| k.to_sym }
                             end

      jobname_input = nil
      inputs.each do |name,type,desc,default,input_options|
        next unless input_options && input_options[:jobname]
        jobname_input = name
      end

      id = provided_inputs[jobname_input].gsub('/', '·') if id.nil? && jobname_input && provided_inputs[jobname_input]
      id = DEFAULT_NAME if id.nil?
      id = Path.sanitize_filename(id.to_s, 150)

      #{{{ Missing inputs
      missing_inputs = []
      self.inputs.each do |input,type,desc,val,options|
        next unless options && options[:required]
        missing_inputs << input unless provided_input_names.include?(input.to_s) || provided_input_names.include?(input.to_sym)
      end if self.inputs

      if missing_inputs.length == 1
        raise ParameterException, "Input '#{missing_inputs.first}' is required but was not provided or is nil"
      end

      if missing_inputs.length > 1
        raise ParameterException, "Inputs #{Misc.humanize_list(missing_inputs)} are required but were not provided or are nil"
      end

      #{{{ Process inputs
      job_inputs, non_default_inputs, input_digest_str = process_inputs provided_inputs, id
      non_default_inputs.uniq!
      NamedArray.setup(job_inputs, (@inputs || []).collect{|i| i[0] })
      step_provided_inputs = Hash === provided_inputs ? provided_inputs.slice(*non_default_inputs) : provided_inputs

      #{{{ Dependencies
      compute = {}
      dependencies = dependencies(id, provided_inputs, non_default_inputs, compute)

      #{{{ Overrides
      override_inputs = provided_input_names.select{|k| k.to_s.include?("#")  }
      overriden = override_inputs.any? && dependencies.select{|dep| dep.overrider? || dep.overriden? }.any?

      non_default_inputs.delete_if{|input| override_inputs.include? input }
      non_default_provided_inputs = non_default_inputs & provided_input_names
      non_default_provided_inputs.delete jobname_input if provided_inputs[jobname_input] == id
      non_default_inputs.uniq!

      #{{{ Hash and Path
      if overriden || non_default_provided_inputs.any?
        hash = Misc.digest(:inputs => input_digest_str, :dependencies => dependencies)
        Log.debug "ID #{self.name} #{id} - #{hash}: #{Log.fingerprint(:input_digest => input_digest_str, :non_default_inputs => non_default_inputs, :dependencies => dependencies, overriden: override_inputs)}"
        name = [id, hash] * "_"
      else
        Log.debug "ID #{self.name} #{id} - Clean"
        name = id
      end

      extension = self.extension
      if extension == :dep_task
        extension = nil
        if dependencies.any?
          dep_basename = File.basename(dependencies.last.path)
          if dep_basename.include? "."
            parts = dep_basename.split(".")
            extension = [parts.pop]
            while parts.last.length <= 4
              extension << parts.pop
            end
            extension = extension.reverse * "."
          end
        end
      end

      path = directory[name]
      path = path.set_extension(extension) if extension

      step_provided_inputs = Hash === provided_inputs ? provided_inputs.slice(*non_default_inputs) : provided_inputs
      Step.new path.find, job_inputs, dependencies, id, non_default_inputs, step_provided_inputs, compute, overriden, &self
    end

    return build.call unless memoize
    Persist.memory("Task job #{self.name}", repo: Workflow.job_cache, other: {workflow: self.workflow, task: self.name, id: id, provided_inputs: memory_inputs}, &build)
  end

  def alias?
    @extension == :dep_task
  end

  def load_name(name)
    path = directory[name]
    Step.load path
  end
end
