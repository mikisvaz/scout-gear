require 'fileutils'
require 'tmpdir'
require 'find'

class Step
  def files_dir
    @files_dir ||= begin
                     dir = @path + ".files"
                     if Path === @path
                       @path.annotate(dir)
                     else
                       Path.setup(dir)
                     end
                     dir = dir.find
                     dir.pkgdir = self
                     dir
                   end
  end

  def files_dir=(dir)
    @files_dir = dir
  end

  def file(file = nil)
    dir = files_dir
    Path.setup(dir) unless Path === dir
    return dir if file.nil?
    dir[file]
  end

  def files(return_path: false)
    files_dir.glob("**/*").reject{|path| File.directory? path }.collect do |path|
      return_path ? path : Misc.path_relative_to(files_dir, path)
    end
  end

  def bundle_files
    [path, info_file, files_dir.glob("**/*")].flatten.select{|f| Open.exist?(f) }
  end

  # Export a completed job under a meaningful name, without changing its
  # persistence identity or copying its dependency closure. The original
  # metadata is authoritative; the exported metadata is an independent copy.
  # Deliberately refuse symlinks and special files: exporting a linked tree
  # needs a separate policy for its targets, particularly for sandbox callers.
  def save_as(destination)
    destination = File.expand_path(destination.to_s)
    source = path.to_s
    metadata = info_file.to_s
    auxiliary = files_dir.to_s
    unless status.to_s == 'done' && File.file?(source) && File.file?(metadata) && !streaming?
      raise ParameterException, "Cannot export an incomplete job: #{path}"
    end

    sources = [[source, destination], [metadata, destination + '.info']]
    if File.exist?(auxiliary) || File.symlink?(auxiliary)
      raise ParameterException, "Invalid job files directory: #{auxiliary}" unless File.directory?(auxiliary)
      sources << [auxiliary, destination + '.files']
    end
    sources.each do |src, _|
      Find.find(src) do |entry|
        stat = File.lstat(entry)
        unless stat.file? || stat.directory?
          raise ParameterException, "Cannot export symlink or special file: #{entry}"
        end
      end
    end

    targets = [destination, destination + '.info', destination + '.files']
    parent = File.dirname(destination)
    if File.directory?(auxiliary)
      auxiliary_root = File.realpath(auxiliary)
      ancestor = parent
      ancestor = File.dirname(ancestor) until File.directory?(ancestor) || ancestor == File.dirname(ancestor)
      physical_ancestor = File.realpath(ancestor)
      if parent == auxiliary_root || parent.start_with?(auxiliary_root + "/") ||
         physical_ancestor == auxiliary_root || physical_ancestor.start_with?(auxiliary_root + "/")
        raise ParameterException, "Cannot export into the job\'s own files directory"
      end
    end
    FileUtils.mkdir_p(parent)
    lock = destination + '.save_as.lock'
    published = []
    # Concurrent exports to the same destination fail rather than overwrite.
    Dir.mkdir(lock)
    begin
      targets.each do |target|
        if File.exist?(target) || File.symlink?(target)
          raise ParameterException, "Export destination already exists: #{target}"
        end
      end
      Dir.mktmpdir('.scout-export-', parent) do |stage|
        sources.each_with_index do |(src, _), i|
          FileUtils.cp_r(src, File.join(stage, i.to_s), preserve: true)
        end
        # Publish the primary result last: a Step must not appear done while
        # its metadata or auxiliary files are still being copied.
        (1...sources.length).to_a.push(0).each do |i|
          target = sources[i].last
          if File.exist?(target) || File.symlink?(target)
            raise ParameterException, "Export destination already exists: #{target}"
          end
          File.rename(File.join(stage, i.to_s), target)
          published << target
        end
      end
    rescue Exception
      published.reverse_each { |target| FileUtils.rm_rf(target) }
      raise
    ensure
      Dir.rmdir(lock)
    end
    Path.setup(destination)
  end

  def copy_linked_files_dir
    if File.symlink?(self.files_dir)
      begin
        realpath = Open.realpath(self.files_dir)
        Open.rm self.files_dir
        Open.link_dir realpath, self.files_dir
      rescue
        Log.warn "Copy files_dir for #{self.workflow_short_path} failed: " + $!.message
      end
    end
  end

end
