# frozen_string_literal: true

require "fileutils"
require_relative "../kompo_ignore"

module Kompo
  # Copy project files (entrypoint and additional files) to working directory
  class CopyProjectFiles < Taski::Task
    exports :entrypoint_path, :additional_paths

    def run
      work_dir = WorkDir.path
      project_dir = Taski.args.fetch(:project_dir, Taski.env.working_directory) || Taski.env.working_directory
      entrypoint = Taski.args.fetch(:entrypoint, "main.rb")
      files = Taski.args.fetch(:files, [])

      # Copy entrypoint (preserve relative path structure)
      src_entrypoint = File.expand_path(File.join(project_dir, entrypoint))
      raise "Entrypoint not found: #{src_entrypoint}" unless File.exist?(src_entrypoint)

      # Validate source is inside project_dir
      real_project_dir = File.realpath(project_dir)
      real_src = File.realpath(src_entrypoint)
      unless real_src.start_with?(real_project_dir + File::SEPARATOR) || real_src == real_project_dir
        raise "Entrypoint path escapes project directory: #{entrypoint}"
      end

      # MakeMainC embeds this export verbatim into main.c, before MakeFsC expands it
      # for PATHS. kompo-vfs takes Path::parent() of it as the WORKING_DIR, and
      # parent() does not collapse "..": the parent of "/work/lib/../main.rb" is
      # "/work/lib/..", which breaks every relative lookup after it.
      @entrypoint_path = File.expand_path(File.join(work_dir, entrypoint))
      FileUtils.mkdir_p(File.dirname(@entrypoint_path))
      FileUtils.cp(src_entrypoint, @entrypoint_path)
      puts "Copied entrypoint: #{entrypoint}"

      # Copy additional files/directories
      @additional_paths = []
      files.each do |file|
        src = File.expand_path(File.join(project_dir, file))
        next unless File.exist?(src)

        # Validate source is inside project_dir
        real_src = File.realpath(src)
        unless real_src.start_with?(real_project_dir + File::SEPARATOR) || real_src == real_project_dir
          warn "Skipping path that escapes project directory: #{file}"
          next
        end

        dest = File.join(work_dir, file)

        # Validate destination is inside work_dir
        real_work_dir = File.realpath(work_dir)
        expanded_dest = File.expand_path(dest)
        unless expanded_dest.start_with?(real_work_dir + File::SEPARATOR) || expanded_dest == real_work_dir
          warn "Skipping path that would escape work directory: #{file}"
          next
        end

        if File.directory?(src)
          # Special handling for "." - copy directory contents directly to work_dir
          if file == "." || real_src == real_project_dir
            # Not work_dir itself: the installed gems are in there as well, and their
            # .so files must stay out. Ruby would find and dlopen those instead of
            # the extensions linked into the binary.
            copied = copy_directory_contents(src, work_dir)
            # MakeFsC only asks .kompoignore about what it finds in a directory.
            ignore = KompoIgnore.new(project_dir)
            @additional_paths.concat(copied.reject { |path| ignore.ignore?(File.basename(path)) })
          else
            FileUtils.mkdir_p(dest)
            FileUtils.cp_r(src, File.dirname(dest))
            @additional_paths << dest
          end
        else
          FileUtils.mkdir_p(File.dirname(dest))
          FileUtils.cp(src, dest)
          @additional_paths << dest
        end
        puts "Copied: #{file}"
      end
    end

    def clean
      work_dir = WorkDir.path
      return unless work_dir && Dir.exist?(work_dir)

      real_work_dir = File.realpath(work_dir)
      files = Taski.args.fetch(:files, [])

      # Clean up copied files (with path validation)
      if @entrypoint_path
        expanded_path = File.expand_path(@entrypoint_path)
        FileUtils.rm_f(@entrypoint_path) if expanded_path.start_with?(real_work_dir + File::SEPARATOR)
      end

      files.each do |file|
        path = File.join(work_dir, file)
        expanded_path = File.expand_path(path)
        # Only delete if path is inside work_dir
        FileUtils.rm_rf(path) if expanded_path.start_with?(real_work_dir + File::SEPARATOR) && File.exist?(path)
      end
      puts "Cleaned up project files"
    end

    private

    def copy_directory_contents(src_dir, dest_dir)
      # Copy all files and directories from src_dir directly into dest_dir, and
      # return where they went
      Dir.children(src_dir).map do |child|
        src_path = File.join(src_dir, child)
        dest_path = File.join(dest_dir, child)

        if File.directory?(src_path)
          FileUtils.cp_r(src_path, dest_path)
        else
          FileUtils.cp(src_path, dest_path)
        end

        dest_path
      end
    end
  end
end
