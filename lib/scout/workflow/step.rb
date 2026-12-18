require 'scout/path'
require 'scout/persist'
require 'scout/semaphore'
require_relative 'step/info'
require_relative 'step/status'
require_relative 'step/load'
require_relative 'step/file'
require_relative 'step/dependencies'
require_relative 'step/provenance'
require_relative 'step/config'
require_relative 'step/progress'
require_relative 'step/inputs'
require_relative 'step/children'
require_relative 'step/archive'

class Step

  attr_accessor :path, :inputs, :dependencies, :id, :task, :tee_copies, :non_default_inputs, :provided_inputs, :compute, :overriden_task, :overriden_workflow, :workflow, :exec_context, :overriden
  def initialize(path = nil, inputs = nil, dependencies = nil, id = nil, non_default_inputs = nil, provided_inputs = nil, compute = nil, overriden = nil, exec_context: nil, &task)
    @path = path
    @inputs = inputs
    @dependencies = dependencies
    @id = id
    @non_default_inputs = non_default_inputs
    @provided_inputs = provided_inputs
    @compute = compute
    @overriden = overriden unless overriden.nil?
    @task = task
    @mutex = Mutex.new
    @tee_copies = 1
    @exec_context = exec_context || self
  end

  def synchronize(&block)
    @mutex.synchronize(&block)
  end

  def provided_inputs
    @provided_inputs ||= begin
                           if info_file && Open.exists?(info_file)
                             info[:provided_inputs]
                           else
                             {}
                           end
                         end
  end

  def non_default_inputs
    @non_default_inputs ||= begin
                  if info_file && Open.exists?(info_file)
                    info[:non_default_inputs]
                  else
                    []
                  end
                end
  end


  def inputs
    @inputs ||= begin
                  if info_file && Open.exists?(info_file)
                    inputs = info[:inputs]
                    NamedArray.setup(inputs, info[:input_names]) if inputs && info[:input_names]
                    inputs
                  else
                    NamedArray.setup([], [])
                  end
                end
  end

  def dependencies
    @dependencies ||= begin
                        if info_file && Open.exists?(info_file) && info[:dependencies]
                          info[:dependencies].collect do |path|
                            path = path.last if Array === path
                            Step.load(path)
                          end
                        else
                          []
                        end
                      end
  end

  attr_accessor :type
  def type
    @type ||= (@task.respond_to?(:type) && @task.type) ? @task.type : info[:type]
  end

  def name
    @name ||= File.basename(@path)
  end

  def short_path
    [workflow.to_s, task_name, name] * "/"
  end

  def clean_name
    return @id if @id
    return info[:clean_name] if info.include? :clean_name
    if m = name.match(/(.+?)(?:_[a-z0-9]{32})?(?:\..*)?$/)
      return m[1]
    end
    return name.split(".").first
  end

  attr_accessor :task_name

  def task_name
    return @task_name if @task_name
    @task_name ||= @task.name if @task.respond_to?(:name)
    @task_name ||= info[:task_name] if Open.exist?(info_file)
    @task_name ||= path.split("/")[-2]
  end

  def workflow
    return @workflow if @workflow
    @workflow ||= @task.workflow if Task === @task
    @workflow ||= info[:workflow] if info_file && Open.exist?(info_file)
    @workflow ||= path.split("/")[-3]
  end

  def full_task_name
    return nil if task_name.nil?
    return task_name.to_s if workflow.nil?
    [workflow, task_name] * "#"
  end

  def exec

    if inputs
      if Task === task
        types = task.inputs.collect{|name,type| type }
        new_inputs = inputs.zip(types).collect{|input,info|
          type, desc, default, options = info
          next input unless Step === input
          input.join if input.streaming?
          Task.format_input(input.join.path, type, options)
        }
      else
        if Hash === inputs
          new_inputs = inputs.values
        else
          new_inputs = inputs
        end
        new_inputs = new_inputs.collect{|input|
          Step === input ? input.load : input
        }
      end
      inputs = new_inputs
    end

    @result = begin
                @in_exec = true
                @exec_context.instance_exec(*inputs, &task)
              ensure
                @in_exec = false
              end
  end

  def tmp_path
    @tmp_path ||= begin
                    basename = File.basename(@path)
                    dirname = File.dirname(@path)
                    tmp_path = File.join(dirname, '.' + basename)
                    @path.setup(tmp_path) if Path === @path
                    tmp_path
                  end
  end

  attr_reader :result
  def run(stream = false)
    case stream
    when TrueClass, :stream
      no_load = :stream
    when :no_load
      no_load = true
    else
      no_load = false
    end

    if done?
      if no_load
        if no_load == :stream
          return self.stream
        else
          return self.path
        end
      else
        return @result || self.load
      end
    end

    return @result || self.load if done?

    begin
      prepare_dependencies
    rescue => e
      exception_encoded = Step.encode_exception e
      merge_info :status => :error, :exception => exception_encoded, :end => Time.now, :backtrace => e.backtrace, :message => "#{e.class}: #{e.message}"
      raise $!
    end

    begin


      @result = Persist.persist(name, type, :path => path, :tee_copies => tee_copies, no_load: no_load) do
        input_names = (task.respond_to?(:inputs) && task.inputs) ? task.inputs.collect{|name,_| name} : []


        reset_info :status => :setup, :issued => Time.now,
          :pid => Process.pid, :pid_hostname => Misc.hostname,
          :task_name => task_name, :workflow => workflow.to_s,
          :provided_inputs => IndiferentHash.serializable(provided_inputs),
          :non_default_inputs => non_default_inputs,
          :inputs => IndiferentHash.serializable(inputs), :input_names => input_names, :type => type,
          :dependencies => (dependencies || []) .collect{|d| d.path }

        run_dependencies

        set_info :start, Time.now
        log :start
        @exec_result = exec

        if @exec_result.nil? && Open.exist?(self.tmp_path) && ! Open.exist?(self.path)
          Open.mv self.tmp_path, self.path
        else
          @exec_result = @exec_result.stream if @exec_result.respond_to?(:stream) && ! (TSV === @exec_result)
        end

        @exec_result

        if (IO === @exec_result || StringIO === @exec_result) && (ENV["SCOUT_NO_STREAM"] == "true" || ! stream)
          Open.sensible_write(self.path, @exec_result)
          @exec_result = nil
        else
          (@exec_result.nil? && ! Open.exists?(self.path)) ? '' : @exec_result
        end
      end

      if TrueClass === no_load
        consume_all_streams if streaming?
        @result = nil
      elsif no_load && ! (IO === @result)
        @result = nil
      end

      @result
    rescue Exception => e
      begin
        begin
          merge_info :status => :error, :exception => Step.encode_exception(e), :end => Time.now,
                     :backtrace => e.backtrace, :message => "#{e.class}: #{e.message}"
        rescue StandardError => metadata_error
          Log.exception metadata_error
        end
        abort_dependencies
      ensure
        raise e
      end
    ensure
      unless e || error? || aborted?
        if @result && streaming?
          # A short producer can fail before the stream is returned to us.
          # Register after logging, so :streaming cannot overwrite :error.
          result = @result
          log :streaming
          reported = false
          report_lock = Mutex.new
          report_failure = proc do |exception|
            report_lock.synchronize do
              next if reported
              reported = true
              if exception.nil? || Aborted === exception || Interrupt === exception
                merge_info :status => :aborted, :end => Time.now
              else
                merge_info :status => :error, :exception => Step.encode_exception(exception),
                           :backtrace => exception.backtrace, :end => Time.now,
                           :message => "#{exception.class}: #{exception.message}"
              end
            end
          rescue StandardError => metadata_error
            Log.exception metadata_error
          end
          ConcurrentStream.setup(result, abort_callback: report_failure) do
            merge_info :status => :done, :end => Time.now
          end
          report_failure.call(result.stream_exception) if result.aborted?
        else
          merge_info :status => :done, :end => Time.now
        end
      end
    end
  end

  def fork(noload = false, semaphore = nil)
    pid = Process.fork do
      Signal.trap(:TERM) do
        raise Aborted, "Recieved TERM Signal on forked process #{Process.pid}"
      end
      reset_info status: :queue, pid: Process.pid unless present?
      if semaphore
        ScoutSemaphore.synchronize(semaphore) do
          run(noload)
        end
      else
        run(noload)
      end
      join
      exit! 0
    end
    Process.detach pid
    grace
    self
  end

  def done?
    @done ||= Open.exist?(path)
  end

  def streaming?
    @take_stream || IO === @result || StringIO === @result
  end

  def stream
    synchronize do
      if streaming? && ! @result.nil?
        if @result.next
          Log.debug "Taking result #{Log.fingerprint @result} next #{Log.fingerprint @result.next}"
        else
          Log.debug "Taking result #{Log.fingerprint @result}"
        end

        @take_stream, @result = @result, @result.next

        return @take_stream
      end
    end

    if done?
      Open.open(self.path)
    else
      if running? || waiting?
        join
        Open.open(self.path)
      else
        exec
      end
    end
  end

  def consume_all_streams
    threads = []
    while @result && streaming? && stream = self.stream
      threads << Open.consume_stream(stream, true)
    end

    threads.compact!

    threads.each do |t|
      begin
        t.join
      rescue Exception => primary
        # Signal every consumer before waiting. A sibling may need the
        # remaining readers to stop before its join can finish.
        threads.each { |other| other.raise(Aborted) if other.alive? }
        threads.each do |other|
          begin
            other.join
          rescue Exception => secondary
            Log.low secondary.message unless secondary.equal?(primary) || Aborted === secondary
          end
        end
        raise primary
      end
    end
  end

  def present?
    Open.exist?(path) ||
      Open.exist?(info_file) ||
      Open.exist?(files_dir)
  end

  def grace
    while ! present?
      sleep 0.1
    end
    self
  end

  def terminated?
    ! @in_exec && (done? || error? || aborted?)
  end

  def join
    consume_all_streams
    while @result.nil? && (present? && ! (terminated? || done?))
      sleep 0.1
    end

    Misc.wait_child info[:pid] if info[:pid]

    raise self.exception if self.exception

    raise "Error in job #{self.path}" if self.error? or self.aborted?

    self
  end

  def produce(with_fork: false)
    continue = config :continue, :job, :job_error, :recoverable_error, :error, default: true
    clean(continue: continue) if error? && recoverable_error?
    if with_fork
      self.fork
      self.join
    else
      run(:no_load)
    end
    self
  end

  def load
    return @result unless @result.nil? || streaming?
    join
    done? ? Persist.load(path, type) : exec
  end

  def step(task_name)
    task_name = task_name.to_sym
    dependencies.each do |dep|
      return dep if dep.task_name && dep.task_name.to_sym == task_name
      return dep if dep.overriden_task && dep.overriden_task.to_sym == task_name
    end
    dependencies.each do |dep|
      return dep if dep.task_name && dep.task_name.to_sym == task_name
      return dep if dep.overriden_task && dep.overriden_task.to_sym == task_name
      rec_dep = dep.step(task_name)
      return rec_dep if rec_dep
    end
    nil
  end

  def identify_path
    Resource.identify path
  end

  def digest_str
    "Step: " + identify_path
  end

  def fingerprint
    digest_str
  end

  def task_signature
    workflow_name = String === workflow ? workflow : workflow.name
    [workflow_name, task_name] * "#"
  end

  def alias?
    task.alias? if task
  end
end
