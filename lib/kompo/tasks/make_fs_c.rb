# frozen_string_literal: true

require "erb"
require "fileutils"
require "find"

module Kompo
  # Generate fs.c, which embeds the files, and the data file it includes
  # Required context:
  #   - gems: Array of gem paths to embed
  #   - ruby_std_libs: Array of Ruby standard library paths to embed
  #   - bundler_config: Path to .bundle/config (if using Gemfile)
  # Dependencies provide:
  #   - WorkDir.path
  #   - CopyProjectFiles.entrypoint_path
  class MakeFsC < Taski::Task
    exports :path

    # Holds the bytes that fs.c includes. Hidden and prefixed, because project files
    # are copied into the same directory and must not be overwritten.
    DATA_FILE = ".kompo_fs_data"

    # File extensions to skip when embedding
    SKIP_EXTENSIONS = %w[
      .so .bundle .c .h .o .java .jar .gz .dat .sqlite3 .exe
      .gem .out .png .jpg .jpeg .gif .bmp .ico .svg .webp .ttf .data
    ].freeze

    # Directory names to prune when traversing
    PRUNE_DIRS = %w[.git ports logs spec .github docs exe _ruby].freeze

    def run
      @work_dir = WorkDir.path
      @path = File.join(@work_dir, "fs.c")
      @data_path = File.join(@work_dir, DATA_FILE)
      # A work_dir kept from an earlier build may itself be walked below, and would
      # then embed the previous data as if it were a project file.
      FileUtils.rm_f(@data_path)

      # Get original paths for Ruby standard library cache support
      # When Ruby is restored from cache, standard library paths are from the original build
      # We need to embed Ruby stdlib files with those original paths so the VFS can find them
      # Project files and gems use current work_dir paths (no replacement needed)
      @original_ruby_install_dir = InstallRuby.original_ruby_install_dir
      @current_ruby_install_dir = InstallRuby.ruby_install_dir

      # Initialize .kompoignore handler
      project_dir = Taski.args.fetch(:project_dir, Taski.env.working_directory) || Taski.env.working_directory
      @kompo_ignore = KompoIgnore.new(project_dir)
      puts "Using .kompoignore from #{project_dir}" if @kompo_ignore.enabled?

      @file_bytes = String.new(encoding: Encoding::BINARY)
      @paths = []
      @file_sizes = [0]
      @added_paths = Set.new
      @duplicate_count = 0
      @verbose = Taski.args.fetch(:verbose, false)
      @compress = Taski.args.fetch(:compress, false)

      # Compression-related variables (initialized later if compression is enabled)
      @compressed_data = nil
      @original_total_size = 0
      @compressed_total_size = 0

      # kompo-vfs assigns node IDs in PATHS order and inherits the per-directory (so
      # per-gem) locality this emission order produces. Do not sort PATHS globally or
      # otherwise regroup it: nothing fails loudly, the VFS just gets slower.
      group("Collecting files") do
        collect_embed_paths.each do |category, paths|
          skip_ext = category != :project

          paths.each do |embed_path|
            expand_path = File.expand_path(embed_path)
            unless File.exist?(expand_path)
              warn "warn: #{expand_path} does not exist. Skipping."
              next
            end

            if File.directory?(expand_path)
              process_directory(expand_path, skip_extensions: skip_ext)
            else
              add_file(expand_path)
            end
          end
        end
        duplicate_info = @duplicate_count.positive? ? " (#{@duplicate_count} duplicates skipped)" : ""
        puts "Collected #{@file_sizes.size - 1} files#{duplicate_info}"
      end

      group("Generating fs.c") do
        # Compress files if compression is enabled
        compress_files if @compress
        File.binwrite(@data_path, @compressed_data || @file_bytes)

        context = build_template_context

        template_path = File.join(__dir__, "..", "..", "fs.c.erb")
        template = ERB.new(File.read(template_path))
        File.write(@path, template.result(binding))

        if @compress
          puts "Generated: fs.c (compressed: #{@compressed_total_size} bytes, original: #{@original_total_size} bytes)"
        else
          puts "Generated: fs.c (#{@file_bytes.bytesize} bytes)"
        end
      end
    end

    def clean
      return unless @path && File.exist?(@path)

      FileUtils.rm_f([@path, @data_path])
      puts "Cleaned up fs.c"
    end

    private

    def collect_embed_paths
      project_paths = [CopyProjectFiles.entrypoint_path, *CopyProjectFiles.additional_paths]

      other_paths = []
      if CopyGemfile.gemfile_exists
        other_paths.push(
          File.join(@work_dir, "Gemfile"),
          File.join(@work_dir, "Gemfile.lock"),
          *CopyGemfile.gemspec_paths,
          BundleInstall.bundler_config_path,
          BundleInstall.bundle_ruby_dir
        )
      end
      other_paths.concat(CheckStdlibs.paths)

      {project: project_paths.compact, other: other_paths.compact}
    end

    def process_directory(dir_path, skip_extensions: true)
      # Resolve base directory to ensure symlink safety
      real_base = File.realpath(dir_path)

      # Find's sorted depth-first walk is what produces the locality #run relies on;
      # Dir.glob("**/*") is not a drop-in replacement.
      Find.find(dir_path) do |path|
        # Prune certain directories
        if File.directory?(path)
          base = File.basename(path)
          Find.prune if PRUNE_DIRS.any? { |d| base == d || path.end_with?("/#{d}") }
          next
        end

        # Skip symlinks that escape the base directory (symlink traversal prevention)
        if File.symlink?(path)
          real_path = File.realpath(path)
          unless real_path.start_with?(real_base)
            warn "warn: Skipping symlink escaping base directory: #{path} -> #{real_path}"
            next
          end
        end

        # Skip certain file extensions (only for non-project paths like gems/stdlib)
        if skip_extensions
          next if SKIP_EXTENSIONS.any? { |ext| path.end_with?(ext) }
          next if path.end_with?("selenium-manager")
        end

        # Skip files matching .kompoignore patterns
        next if should_ignore?(path)

        add_file(path)
      end
    end

    # Check if a file should be ignored based on .kompoignore patterns
    # Only applies to files under work_dir (Ruby standard library is excluded)
    def should_ignore?(absolute_path)
      return false unless @kompo_ignore&.enabled?
      return false unless absolute_path.start_with?(@work_dir)

      relative_path = absolute_path.sub("#{@work_dir}/", "")
      @kompo_ignore.ignore?(relative_path).tap do |ignored|
        puts "Ignoring (via .kompoignore): #{relative_path}" if ignored
      end
    end

    def add_file(path)
      # Keep original paths for VFS - the caching system already ensures
      # the same work_dir path is reused across builds via metadata.json
      # Ruby's $LOAD_PATH uses work_dir paths, so embedded files must match.
      # Inert today: InstallRuby sets original_ruby_install_dir to ruby_install_dir
      # on every code path, so this replacement never fires.
      embedded_path = if @current_ruby_install_dir != @original_ruby_install_dir && path.start_with?(@current_ruby_install_dir)
        # Ruby install dir path replacement for cache compatibility (when paths differ)
        path.sub(@current_ruby_install_dir, @original_ruby_install_dir)
      else
        path
      end

      # Two source paths can collapse onto one embedded path, and emitting it twice
      # would orphan the earlier bytes in FILES: kompo-vfs keeps only the last entry
      # for a given path.
      if @added_paths.include?(embedded_path)
        @duplicate_count += 1
        puts "skip: duplicate path #{path}" if @verbose
        return
      end
      @added_paths.add(embedded_path)

      puts "#{path} -> #{embedded_path}" if path != embedded_path

      # Use binread for binary-safe reading (preserves exact bytes without encoding conversion)
      content = File.binread(path)
      byte_size = content.bytesize
      path_bytes = embedded_path.bytes << 0 # null-terminated

      @file_bytes << content
      @paths.concat(path_bytes)
      prev_size = @file_sizes.last
      @file_sizes << (prev_size + byte_size)
    end

    def build_template_context
      # An unnormalized work_dir would not break the build, it would ship a binary
      # whose VFS never matches anything (see WorkDir#canonical_path). Fail loudly
      # rather than repairing it here, so the upstream regression gets fixed.
      unless @work_dir == File.realpath(@work_dir)
        raise "work_dir must be a canonical absolute path, got: #{@work_dir.inspect}"
      end

      FsCTemplateContext.new(
        work_dir: @work_dir,
        data_path_literal: asm_string_in_c(@data_path)
      )
    end

    # The path is a string of the assembler inside a string of C, so it has to be
    # escaped once for each of them. TMPDIR decides what it contains.
    def asm_string_in_c(path)
      escaped_for_asm = path.b.gsub(/["\\]/n) { |c| "\\#{c}" }.gsub(/[\x00-\x1f\x7f]/n) { |c| format("\\%03o", c.ord) }
      escaped_for_asm.gsub(/["\\]/n) { |c| "\\#{c}" }.force_encoding(path.encoding)
    end

    # Compress all file data using zlib
    def compress_files
      require "zlib"

      @compressed_data = Zlib.deflate(@file_bytes, Zlib::BEST_COMPRESSION)
      @original_total_size = @file_bytes.bytesize
      @compressed_total_size = @compressed_data.bytesize

      ratio = (1.0 - (@compressed_total_size.to_f / @original_total_size)) * 100
      puts "Compression: #{@original_total_size} -> #{@compressed_total_size} bytes (#{ratio.round(1)}% reduction)"
    end

    # Struct for fs.c template variables
    FsCTemplateContext = Struct.new(:work_dir, :data_path_literal, keyword_init: true)
  end
end
