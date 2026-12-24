# frozen_string_literal: true

require_relative "../test_helper"
require "open3"
require "zlib"

class MakeMainCTest < Minitest::Test
  include Taski::TestHelper::Minitest
  include TaskTestHelpers

  def test_make_main_c_generates_file
    with_tmpdir do |tmpdir|
      tmpdir << "work/"
      work_dir = File.join(tmpdir, "work")
      main_c_path = File.join(work_dir, "main.c")
      entrypoint = File.join(work_dir, "main.rb")

      mock_task(Kompo::WorkDir, path: work_dir, original_dir: tmpdir)
      mock_task(Kompo::CopyProjectFiles, entrypoint_path: entrypoint, additional_paths: [])
      mock_task(Kompo::BuildNativeGem, exts: [], exts_dir: nil)
      mock_task(Kompo::CopyGemfile, gemfile_exists: false)
      mock_task(Kompo::FindNativeExtensions, extensions: [])
      mock_task(Kompo::InstallRuby,
        ruby_version: "3.4.1",
        ruby_build_path: "/path/to/build",
        ruby_path: "/path/to/ruby",
        ruby_install_dir: "/path/to/install",
        original_ruby_install_dir: "/path/to/install",
        ruby_major_minor: "3.4")
      mock_task(Kompo::BundleInstall,
        bundle_ruby_dir: nil,
        bundler_config_path: nil)

      path = Kompo::MakeMainC.path

      assert_equal main_c_path, path
      assert File.exist?(main_c_path), "main.c should be generated"
      content = File.read(main_c_path)
      assert_includes content, "ruby_init"
    end
  end
end

class MakeFsCTest < Minitest::Test
  include Taski::TestHelper::Minitest
  include TaskTestHelpers

  def test_make_fs_c_generates_file
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint)

      path = Kompo::MakeFsC.path

      assert_equal File.join(work_dir, "fs.c"), path
      assert File.exist?(path), "fs.c should be generated"
      content = File.read(path)
      assert_includes content, "KOMPO_EMBED(FILES, "
      assert_includes content, "const char PATHS[]"
    end
  end

  def test_make_fs_c_with_additional_paths
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      tmpdir << ["work/lib/app.rb", "class App; end"]
      lib_dir = File.join(work_dir, "lib")

      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint, additional_paths: [lib_dir])

      path = Kompo::MakeFsC.path

      assert File.exist?(path)
      assert_includes File.read(path), "KOMPO_EMBED(FILES, "
    end
  end

  def test_make_fs_c_prunes_git_directories
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      tmpdir << ["work/lib/app.rb", "class App; end"] \
             << ["work/lib/.git/config", "git config"]
      lib_dir = File.join(work_dir, "lib")

      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint, additional_paths: [lib_dir])

      path = Kompo::MakeFsC.path

      assert File.exist?(path)
      refute_includes File.read(path), "git config"
    end
  end

  def test_make_fs_c_handles_nonexistent_path
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint, additional_paths: ["/nonexistent/path"])

      path = Kompo::MakeFsC.path

      assert File.exist?(path)
    end
  end

  def test_make_fs_c_skips_binary_extensions
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      tmpdir << ["work/test.so", "binary"] \
             << ["work/test.o", "object"] \
             << ["work/image.png", "image"]

      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint)

      path = Kompo::MakeFsC.path

      assert File.exist?(path)
    end
  end

  def test_make_fs_c_with_gemfile
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir, content: "require 'bundler/setup'")
      tmpdir << "work/bundle/ruby/3.4.0/" \
             << ["work/.bundle/config", "BUNDLE_PATH: bundle"] \
             << ["work/Gemfile", "source 'https://rubygems.org'"] \
             << ["work/Gemfile.lock", "GEM\n  specs:\n"]

      bundle_dir = File.join(work_dir, "bundle", "ruby", "3.4.0")
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint,
        gemfile_exists: true,
        bundler_config_path: File.join(work_dir, ".bundle", "config"),
        bundle_ruby_dir: bundle_dir)

      path = Kompo::MakeFsC.path

      assert File.exist?(path)
    end
  end

  def test_make_fs_c_with_kompoignore
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      tmpdir << ["project/.kompoignore", "*.log\ntmp/"]
      project_dir = File.join(tmpdir, "project")

      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint)

      path = Kompo::MakeFsC.path(args: {project_dir: project_dir})

      assert File.exist?(path)
    end
  end

  def test_make_fs_c_ignores_files_matching_kompoignore
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      tmpdir << ["work/debug.log", "DEBUG LOG CONTENT"] \
             << ["work/tmp/cache.txt", "TEMP CACHE CONTENT"] \
             << ["project/.kompoignore", "*.log\ntmp/"]
      project_dir = File.join(tmpdir, "project")

      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint)

      path = Kompo::MakeFsC.path(args: {project_dir: project_dir})
      path_list = decode_embedded_paths(File.read(path))
      refute path_list.any? { |p| p.include?("debug.log") }
      refute path_list.any? { |p| p.include?("cache.txt") }
      assert path_list.any? { |p| p.include?("main.rb") }
    end
  end

  def test_make_fs_c_skips_symlinks_escaping_base_directory
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      tmpdir << ["work/lib/app.rb", "class App; end"] \
             << ["outside/secret.rb", "SECRET_DATA"]
      lib_dir = File.join(work_dir, "lib")
      outside_dir = File.join(tmpdir, "outside")

      # Create a symlink in lib_dir pointing to outside_dir
      symlink_path = File.join(lib_dir, "external_link")
      File.symlink(outside_dir, symlink_path)

      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint, additional_paths: [lib_dir])

      path = Kompo::MakeFsC.path

      # Verify fs.c was generated
      assert File.exist?(path)
      content = File.read(path)

      # The symlink target content should NOT be included
      refute_includes content, "SECRET_DATA"

      # Regular file should still be included
      path_list = decode_embedded_paths(content)
      assert path_list.any? { |p| p.include?("app.rb") }
    end
  end

  def test_make_fs_c_allows_symlinks_within_base_directory
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      tmpdir << ["work/lib/real/internal.rb", "INTERNAL_CONTENT"]
      lib_dir = File.join(work_dir, "lib")
      real_dir = File.join(lib_dir, "real")

      # Create a symlink within the same base directory
      symlink_path = File.join(lib_dir, "linked.rb")
      File.symlink(File.join(real_dir, "internal.rb"), symlink_path)

      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint, additional_paths: [lib_dir])

      path = Kompo::MakeFsC.path

      assert File.exist?(path)
      content = File.read(path)

      # Internal symlink content should be included
      path_list = decode_embedded_paths(content)
      assert path_list.any? { |p| p.include?("internal.rb") }
    end
  end

  def test_make_fs_c_handles_binary_content_correctly
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      tmpdir << "work/lib/"
      lib_dir = File.join(work_dir, "lib")

      # Create a file with binary content (non-UTF8 bytes)
      binary_content = "\x00\x01\x02\xFF\xFE\xFD"
      binary_file = File.join(lib_dir, "binary.dat.rb") # Use .rb extension to not be skipped
      File.binwrite(binary_file, binary_content)

      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint, additional_paths: [lib_dir])

      path = Kompo::MakeFsC.path

      assert File.exist?(path)
      assert_includes embedded_data(path), binary_content.b
    end
  end

  def test_make_fs_c_skips_duplicate_files
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)

      # Entrypoint is already added via CopyProjectFiles.entrypoint_path
      # Also add it via additional_paths to simulate "kompo . -e entry.rb" case
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint, additional_paths: [entrypoint])

      path = Kompo::MakeFsC.path

      assert File.exist?(path)
      content = File.read(path)

      # The entrypoint should only appear once, not twice
      path_list = decode_embedded_paths(content)
      entrypoint_count = path_list.count { |p| p == entrypoint }
      assert_equal 1, entrypoint_count, "Entrypoint should only be embedded once"
    end
  end

  def test_make_fs_c_skips_duplicate_files_in_directory
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      tmpdir << ["work/lib/app.rb", "class App; end"]
      lib_dir = File.join(work_dir, "lib")

      # Add the same directory twice to simulate duplicate
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint, additional_paths: [lib_dir, lib_dir])

      path = Kompo::MakeFsC.path

      assert File.exist?(path)
      content = File.read(path)

      # app.rb should only appear once
      path_list = decode_embedded_paths(content)
      app_count = path_list.count { |p| p.end_with?("app.rb") }
      assert_equal 1, app_count, "app.rb should only be embedded once"
    end
  end

  def test_make_fs_c_without_compress_generates_uncompressed
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint)
      path = Kompo::MakeFsC.path(args: {compress: false})

      assert File.exist?(path)
      content = File.read(path)

      # Should have COMPRESSION_ENABLED = 0
      assert_includes content, "const int COMPRESSION_ENABLED = 0"
      # Should embed the data as FILES
      assert_includes content, "KOMPO_EMBED(FILES, "
      # Should have dummy COMPRESSED_FILES
      assert_includes content, "const char COMPRESSED_FILES[] = {0}"
    end
  end

  def test_make_fs_c_with_compress_generates_compressed
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint)

      path = Kompo::MakeFsC.path(args: {compress: true})

      assert File.exist?(path)
      content = File.read(path)

      # Should have COMPRESSION_ENABLED = 1
      assert_includes content, "const int COMPRESSION_ENABLED = 1"
      # Should embed the data as COMPRESSED_FILES
      assert_includes content, "KOMPO_EMBED(COMPRESSED_FILES, "
      # Should have FILES_BUFFER with size (no static for external linkage)
      assert_match(/^char FILES_BUFFER\[\d+\]/, content)
      # Should have dummy FILES
      assert_includes content, "const char FILES[] = {0}"
    end
  end

  def test_make_fs_c_compressed_data_is_smaller
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      # Create a file with repetitive content that compresses well
      tmpdir << ["work/lib/large.rb", "puts 'hello world'\n" * 100]
      lib_dir = File.join(work_dir, "lib")

      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint, additional_paths: [lib_dir])

      path = Kompo::MakeFsC.path(args: {compress: true})

      assert File.exist?(path)
      content = File.read(path)

      # Extract COMPRESSED_FILES size and FILES_BUFFER_SIZE
      compressed_match = content.match(/const int COMPRESSED_FILES_SIZE = (\d+)/)
      original_match = content.match(/const int FILES_BUFFER_SIZE = (\d+)/)

      assert compressed_match, "Should have COMPRESSED_FILES_SIZE"
      assert original_match, "Should have FILES_BUFFER_SIZE"

      compressed_size = compressed_match[1].to_i
      original_size = original_match[1].to_i

      # Compressed size should be smaller than original
      assert compressed_size < original_size,
        "Compressed size (#{compressed_size}) should be smaller than original (#{original_size})"
    end
  end

  def test_make_fs_c_compressed_can_be_decompressed
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir, content: "TEST_CONTENT_FOR_DECOMPRESSION")
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint)

      path = Kompo::MakeFsC.path(args: {compress: true})
      decompressed = Zlib.inflate(embedded_data(path))

      # The decompressed data should contain our test content
      assert_includes decompressed, "TEST_CONTENT_FOR_DECOMPRESSION"
    end
  end

  def test_make_fs_c_does_not_skip_binary_extensions_for_project_paths
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      tmpdir << ["work/app/assets/logo.png", "PNG_IMAGE_DATA"] \
             << ["work/app/assets/photo.jpg", "JPG_IMAGE_DATA"] \
             << ["work/app/assets/icon.svg", "SVG_DATA"]

      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint,
        additional_paths: [File.join(work_dir, "app")])

      path = Kompo::MakeFsC.path

      assert File.exist?(path)
      content = File.read(path)

      # Project paths should include image files (SKIP_EXTENSIONS not applied)
      path_list = decode_embedded_paths(content)
      assert path_list.any? { |p| p.include?("logo.png") }
      assert path_list.any? { |p| p.include?("photo.jpg") }
      assert path_list.any? { |p| p.include?("icon.svg") }
    end
  end

  def test_make_fs_c_skips_binary_extensions_for_gem_paths
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      gem_prefix = "work/bundle/ruby/3.4.0/gems/nokogiri-1.0"
      tmpdir << ["#{gem_prefix}/lib.rb", "module Nokogiri; end"] \
             << ["#{gem_prefix}/nokogiri.so", "BINARY_SO_DATA"] \
             << ["#{gem_prefix}/image.png", "GEM_PNG_DATA"] \
             << ["#{gem_prefix}/data/table.marshal.gz", "GZIP_DATA"] \
             << ["#{gem_prefix}/data/table.dat", "TABLE"] \
             << ["work/.bundle/config", "BUNDLE_PATH: bundle"] \
             << ["work/Gemfile", "source 'https://rubygems.org'"] \
             << ["work/Gemfile.lock", "GEM\n  specs:\n"]

      gem_dir = File.join(work_dir, "bundle", "ruby", "3.4.0", "gems", "nokogiri-1.0")
      bundle_config_dir = File.join(work_dir, ".bundle")

      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint,
        gemfile_exists: true,
        bundler_config_path: File.join(bundle_config_dir, "config"),
        bundle_ruby_dir: gem_dir)

      path = Kompo::MakeFsC.path

      assert File.exist?(path)
      content = File.read(path)

      # Gem paths should still skip .so and .png files
      path_list = decode_embedded_paths(content)
      refute path_list.any? { |p| p.include?("nokogiri.so") }
      refute path_list.any? { |p| p.include?("image.png") }
      assert path_list.any? { |p| p.include?("lib.rb") }

      # but not data that their code reads
      assert path_list.any? { |p| p.include?("table.marshal.gz") }
      assert path_list.any? { |p| p.include?("table.dat") }
    end
  end

  def test_make_fs_c_skips_binary_extensions_for_stdlib_paths
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      tmpdir << ["ruby_install/lib/ruby/3.4.0/json.rb", "module JSON; end"] \
             << ["ruby_install/lib/ruby/3.4.0/json.so", "BINARY_SO_DATA"]
      stdlib_dir = File.join(tmpdir, "ruby_install", "lib", "ruby", "3.4.0")

      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint, stdlib_paths: [stdlib_dir])

      path = Kompo::MakeFsC.path

      assert File.exist?(path)
      content = File.read(path)

      path_list = decode_embedded_paths(content)
      refute path_list.any? { |p| p.include?("json.so") }
      assert path_list.any? { |p| p.include?("json.rb") }
    end
  end

  def test_make_fs_c_emits_work_dir_as_wd_prefix_of_paths
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint)

      content = File.read(Kompo::MakeFsC.path)
      wd = decode_wd(content)

      # kompo-vfs resolves every embedded path by stripping WD as a raw byte prefix.
      assert_equal work_dir, wd
      assert decode_embedded_paths(content).all? { |p| p.start_with?("#{wd}/") }
    end
  end

  def test_make_fs_c_rejects_unnormalized_work_dir
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      mock_fs_c_dependencies("#{work_dir}/", tmpdir, entrypoint)

      # Shipping a binary whose WD never matches is worse than failing the build.
      error = assert_raises(Taski::AggregateError) { Kompo::MakeFsC.path }
      assert_match(/canonical absolute path/, error.message)
    end
  end

  def test_make_fs_c_rejects_symlinked_work_dir
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      link = File.join(tmpdir, "work_link")
      File.symlink(work_dir, link)

      # An alias is lexically clean but still not the path Ruby reports at runtime.
      mock_fs_c_dependencies(link, tmpdir, entrypoint)

      error = assert_raises(Taski::AggregateError) { Kompo::MakeFsC.path }
      assert_match(/canonical absolute path/, error.message)
    end
  end

  def test_make_fs_c_deduplicates_on_embedded_path
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      tmpdir << ["current/lib/x.rb", "module X; end"] \
             << ["orig/lib/x.rb", "module X; end"]
      current_install = File.join(tmpdir, "current")
      orig_install = File.join(tmpdir, "orig")

      # Diverging install dirs are the one configuration where two distinct source
      # paths collapse onto the same embedded path.
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint,
        ruby_install_dir: current_install,
        original_ruby_install_dir: orig_install,
        stdlib_paths: [File.join(current_install, "lib"), File.join(orig_install, "lib")])

      path_list = decode_embedded_paths(File.read(Kompo::MakeFsC.path))
      embedded = File.join(orig_install, "lib", "x.rb")

      assert_equal 1, path_list.count { |p| p == embedded }
      refute path_list.any? { |p| p.start_with?(current_install) }
    end
  end

  # What kompo-vfs finds at run time, read back from a program linked with fs.c.
  def test_compiled_fs_c_holds_every_byte
    skip "cc is not available" unless compiler?("cc")

    [false, true].each do |compress|
      with_tmpdir do |tmpdir|
        work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
        all_bytes = (0..255).to_a.pack("C*") * 3
        tmpdir << ["work/lib/all bytes.dat", all_bytes] << ["work/lib/empty.rb", ""] << ["work/lib/日本語 \"quoted\".rb", "last"]
        lib_dir = File.join(work_dir, "lib")
        mock_fs_c_dependencies(work_dir, tmpdir, entrypoint, additional_paths: [lib_dir])

        files = read_back(Kompo::MakeFsC.path(args: {compress: compress}), tmpdir)

        expected = [entrypoint, *Dir.glob("#{lib_dir}/*")].to_h { |path| [path.b, File.binread(path)] }
        assert_equal expected, files
      end
    end
  end

  def test_compiled_fs_c_without_any_content
    skip "cc is not available" unless compiler?("cc")

    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir, content: "")
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint)

      assert_equal({entrypoint => ""}, read_back(Kompo::MakeFsC.path, tmpdir))
    end
  end

  def test_compiled_fs_c_in_a_directory_with_an_unusual_name
    skip "cc is not available" unless compiler?("cc")

    ["with space", "quote\"d", "back\\slash", "日本語", "100%d", "new\nline"].each do |name|
      with_tmpdir do |tmpdir|
        tmpdir << ["#{name}/main.rb", "content"]
        work_dir = File.join(tmpdir, name)
        entrypoint = File.join(work_dir, "main.rb")
        mock_fs_c_dependencies(work_dir, tmpdir, entrypoint)

        assert_equal({entrypoint.b => "content"}, read_back(Kompo::MakeFsC.path, tmpdir), name.inspect)
      end
    end
  end

  # The format of macOS differs in section names and in the prefix of symbols. Only a
  # Mac can link it, but clang on any system can produce the object file.
  def test_fs_c_compiles_for_macos
    skip "clang is not available" unless compiler?("clang")

    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir, content: "MACOS_CONTENT")
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint)

      [false, true].product(%w[arm64 x86_64]) do |compress, arch|
        fs_c = Kompo::MakeFsC.path(args: {compress: compress})
        object = File.join(tmpdir, "fs.o")
        output, status = Open3.capture2e("clang", "-target", "#{arch}-apple-macos11", "-O3", "-c", fs_c, "-o", object)
        assert status.success?, output

        data = embedded_data(fs_c)
        section, bytes = macho_symbol(File.binread(object), compress ? "_COMPRESSED_FILES" : "_FILES")
        assert_equal ["__TEXT", "__const"], section
        assert_equal data, bytes.byteslice(0, data.bytesize)
        assert_includes compress ? Zlib.inflate(data) : data, "MACOS_CONTENT"
      end
    end
  end

  def test_make_fs_c_embeds_the_new_content_after_a_file_changed
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir, content: "a longer first version")
      # The work_dir itself is what "kompo ." embeds.
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint, additional_paths: [work_dir])
      assert_equal "a longer first version", embedded_data(Kompo::MakeFsC.path)

      FileUtils.rm_f(File.join(work_dir, "fs.c"))
      File.write(entrypoint, "second")
      path = Kompo::MakeFsC.path

      assert_equal "second", embedded_data(path)
      assert_equal [entrypoint], decode_embedded_paths(File.read(path))
    end
  end

  def test_clean_removes_the_data_as_well
    with_tmpdir do |tmpdir|
      work_dir, entrypoint = setup_work_dir_with_entrypoint(tmpdir)
      mock_fs_c_dependencies(work_dir, tmpdir, entrypoint)

      Kompo::MakeFsC.run_and_clean { assert_path_exists File.join(work_dir, Kompo::MakeFsC::DATA_FILE) }

      assert_equal ["main.rb"], Dir.children(work_dir)
    end
  end

  private

  def setup_work_dir_with_entrypoint(tmpdir, content: "puts 'hello'")
    tmpdir << ["work/main.rb", content]
    work_dir = File.join(tmpdir, "work")
    entrypoint = File.join(work_dir, "main.rb")
    [work_dir, entrypoint]
  end

  def compiler?(name)
    system(name, "--version", out: File::NULL, err: File::NULL)
  end

  def embedded_data(fs_c_path)
    File.binread(File.join(File.dirname(fs_c_path), Kompo::MakeFsC::DATA_FILE))
  end

  READER = <<~C
    #include <stdio.h>
    extern const char FILES[], PATHS[], COMPRESSED_FILES[];
    extern const int COMPRESSION_ENABLED, FILES_SIZE, PATHS_SIZE, COMPRESSED_FILES_SIZE;
    extern const unsigned long long FILES_SIZES[], ORIGINAL_SIZES[];
    int main(void) {
      int count = 0;
      for (int i = 0; i < PATHS_SIZE; i++) count += PATHS[i] == 0;
      int size = COMPRESSION_ENABLED ? COMPRESSED_FILES_SIZE : FILES_SIZE;
      printf("%d %d %d\\n", count, PATHS_SIZE, size);
      fwrite(PATHS, 1, PATHS_SIZE, stdout);
      fwrite(COMPRESSION_ENABLED ? ORIGINAL_SIZES : FILES_SIZES, 8, count + 1, stdout);
      fwrite(COMPRESSION_ENABLED ? COMPRESSED_FILES : FILES, 1, size, stdout);
      return 0;
    }
  C

  # @return [Array] The segment and section a symbol is defined in, and the bytes of
  #   that section from the symbol on
  def macho_symbol(object, name)
    sections = []
    symbols = nil
    position = 32
    object.unpack1("L<", offset: 16).times do
      command, size = object.unpack("L<2", offset: position)
      case command
      when 0x19 # LC_SEGMENT_64
        object.unpack1("L<", offset: position + 64).times do |i|
          sections << object.unpack("Z16Z16Q<Q<L<", offset: position + 72 + 80 * i)
        end
      when 0x2 # LC_SYMTAB
        symbols = object.unpack("L<4", offset: position + 8)
      end
      position += size
    end

    symbol_offset, count, string_offset = symbols
    count.times do |i|
      string_index, _type, section_number, _description, value = object.unpack("L<CCS<Q<", offset: symbol_offset + 16 * i)
      next unless object.unpack1("Z*", offset: string_offset + string_index) == name

      section_name, segment_name, address, size, offset = sections.fetch(section_number - 1)
      start = value - address
      return [[segment_name, section_name], object.byteslice(offset + start, size - start)]
    end
    flunk "#{name} is not defined"
  end

  # @return [Hash{String => String}] Content by path
  def read_back(fs_c_path, tmpdir)
    reader = File.join(tmpdir, "reader")
    File.write("#{reader}.c", READER)
    output, status = Open3.capture2e("cc", "#{reader}.c", fs_c_path, "-o", reader)
    assert status.success?, output

    header, dump = IO.popen([reader], "rb", &:read).split("\n", 2)
    count, paths_size, size = header.split.map(&:to_i)
    paths = dump.byteslice(0, paths_size).split("\0")
    offsets = dump.byteslice(paths_size, (count + 1) * 8).unpack("Q*")
    data = dump.byteslice(paths_size + (count + 1) * 8, size)
    data = Zlib.inflate(data) if File.read(fs_c_path).include?("KOMPO_EMBED(COMPRESSED_FILES, ")
    paths.zip(offsets.each_cons(2)).to_h { |path, (from, to)| [path, data.byteslice(from, to - from)] }
  end

  def decode_byte_array(fs_c_content, name)
    match = fs_c_content.match(/const char #{name}\[\] = \{([^}]+)\}/)
    assert match, "Should have #{name} array"
    match[1].split(",").map(&:to_i).pack("C*")
  end

  def decode_embedded_paths(fs_c_content)
    decode_byte_array(fs_c_content, "PATHS").split("\0")
  end

  def decode_wd(fs_c_content)
    decode_byte_array(fs_c_content, "WD").delete_suffix("\0")
  end

  def mock_fs_c_dependencies(work_dir, tmpdir, entrypoint,
    additional_paths: [],
    gemfile_exists: false,
    gemspec_paths: [],
    bundler_config_path: nil,
    bundle_ruby_dir: nil,
    stdlib_paths: [],
    ruby_install_dir: "/path/to/install",
    original_ruby_install_dir: "/path/to/install")
    mock_task(Kompo::WorkDir, path: work_dir, original_dir: tmpdir)
    mock_task(Kompo::InstallRuby,
      ruby_install_dir: ruby_install_dir,
      original_ruby_install_dir: original_ruby_install_dir,
      ruby_major_minor: "3.4")
    mock_task(Kompo::CopyProjectFiles, entrypoint_path: entrypoint, additional_paths: additional_paths)
    mock_task(Kompo::CopyGemfile, gemfile_exists: gemfile_exists, gemspec_paths: gemspec_paths)
    mock_task(Kompo::BundleInstall, bundler_config_path: bundler_config_path, bundle_ruby_dir: bundle_ruby_dir)
    mock_task(Kompo::CheckStdlibs, paths: stdlib_paths)
  end
end
