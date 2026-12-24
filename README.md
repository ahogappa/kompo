# Kompo
A tool to pack Ruby and Ruby scripts in one binary. This tool is still under development.

## Concept

Kompo makes it dead simple to distribute Ruby applications. Just run one command, and you get a single binary that works anywhere—no Ruby installation required.

```sh
$ kompo
$ ./main  # That's it!
```

### Why Kompo?

- **Dead Simple**: One command to build, one file to distribute. No complex configuration, no build scripts, no Docker containers.

- **Zero Dependencies for Users**: Your users just download and run. No Ruby, no gems, no environment setup—it just works.

- **Full CRuby Compatibility**: Unlike mruby-based solutions, Kompo embeds the official CRuby interpreter. Your existing code, gems, and C extensions work without modification, except where they read [their own files](#files-at-runtime) after loading.

- **Cross-Platform**: Build binaries for macOS and Linux. (Windows support is planned)

- **Batteries Included**: All your gems, including native extensions, are bundled automatically.

### How It Works

Kompo uses a Virtual File System (VFS) to embed Ruby source code, gems, and the Ruby interpreter into a single binary. At runtime, Ruby loads these files as if everything were installed normally on the filesystem.

### Files at Runtime

A packed application sees the files of whoever runs it, like any other command. The embedded ones are visible in two places: while Ruby loads a file, and inside `Kompo.context`.

```ruby
require_relative "lib/app"                 # embedded
File.read(ARGV[0])                         # a file of the user
Kompo.context { File.read("config.yml") }  # embedded, next to the entrypoint
```

- `require`, `require_relative`, `load` and `autoload` find the embedded files without a block. So does everything that runs while they load a file, such as `CONFIG = File.read(...)` at the top of `lib/app.rb`.
- The entrypoint itself and methods called later are outside, also with an absolute path built from `__dir__`.
- Threads and fibers made inside are inside too, for as long as they live.
- `Dir.pwd` inside the block is the directory of the entrypoint, so make a path of the user absolute before going in.

#### When Something Is Not Found

Code that reads its own files after it was loaded needs a block. `File.read` raises, but `Dir[]` is just empty and `File.exist?` false.

| What reads | Where the block goes |
|------------|----------------------|
| A gem that reads its data once, when first used (`i18n`, `public_suffix`, `mini_mime`, `money`, `countries`, `dry-schema`, `aws-partitions`, also `Gem.loaded_specs`) | Around the first use, at the start: `Kompo.context { PublicSuffix::List.default }` |
| A gem that reads its files each time (the templates of `tilt` and `kramdown`, the fonts of `prawn`, the messages of `liquid`) | Around the call that reads them |
| A Rack application with views or static files (Sinatra, the Web UI of Sidekiq) | Around each request: `run ->(env) { Kompo.context { app.call(env) } }` |
| The certificates of a gem (`certifi`) | Around what makes the store: `Kompo.context { OpenSSL::X509::Store.new.add_file(Certifi.where) }`. Give `Net::HTTP` that `cert_store`, as it reads a `ca_file` at each connection |
| A list of files to load, in the entrypoint | Around the list: `Kompo.context { Dir[File.join(__dir__, "plugins/*.rb")] }.each { require _1 }` |
| Zeitwerk set up in the entrypoint | Around `push_dir`, `setup` and `eager_load`. Autoloading later needs nothing |

An application that never reads files of the user can go inside as a whole, which is how every packed application ran before:

```ruby
Kompo.context { App.start }
```

`Kompo` comes with the binary. To run the same program with plain `ruby`, require its stand-in from this gem, which only runs the block. In the binary that line does nothing, whether the gem is packed or not:

```ruby
require "kompo/context"
```

With Bundler, that is `gem "kompo", require: "kompo/context"`. Use paths from `__dir__` in the blocks, as a relative one starts in the current directory there.

This needs Ruby 3.3 or later. With an older `--ruby-version` the embedded files are visible everywhere, and there is no block.

## Installation
```sh
$ gem install kompo
```

## Usage

### Prerequisites

Kompo requires [kompo-vfs](https://github.com/ahogappa/kompo-vfs).

#### macOS (Homebrew required)

On macOS, [Homebrew](https://brew.sh) is required to install kompo-vfs:

```sh
$ brew tap ahogappa/kompo-vfs https://github.com/ahogappa/kompo-vfs.git
$ brew install ahogappa/kompo-vfs/kompo-vfs
```

#### Linux

On Linux, kompo-vfs is automatically built from source. You need to have Cargo (Rust) installed:

```sh
$ curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
```

#### For Development

If you want to use a local build of kompo-vfs, build it manually and use the `--local-vfs-path` option:

```sh
$ git clone https://github.com/ahogappa/kompo-vfs.git
$ cd kompo-vfs
$ cargo build --release
$ kompo --local-vfs-path=/path/to/kompo-vfs ...
```

## Options

```
Usage: kompo [options] [files...]

Options:
    -e, --entrypoint=FILE        Entry point file (default: main.rb)
    -o, --output=DIR             Output directory for the binary
        --ruby-version=VERSION   Ruby version to use (default: current Ruby version)
        --ruby-source=PATH       Path to Ruby source tarball or directory
        --no-cache               Build Ruby from source, ignoring cache
        --no-stdlib              Exclude Ruby standard library from binary
        --no-gemfile             Skip Gemfile processing (no bundle install)
        --local-vfs-path=PATH    Path to local kompo-vfs for development
        --clean[=VERSION]        Clean cache (current version by default, or specify VERSION, or "all")
        --dynamic-libs=LIBS      Keep specified libraries dynamically linked (comma-separated)
        --dry-run                Show final compile command without executing it
        --progress=MODE          Progress display mode: simple (default), log, tree, none
        --init                   Generate default .kompoignore file
    -t, --tree                   Show task dependency tree and exit
    -v, --version                Show version
    -h, --help                   Show this help message

Files:
    Additional files and directories to include in the binary
```

### Option Details

| Option | Description |
|--------|-------------|
| `-e, --entrypoint` | Specifies the main Ruby file to execute. Defaults to `main.rb`. |
| `-o, --output` | Directory where the final binary will be placed. Defaults to current directory. |
| `--ruby-version` | Ruby version to embed. Kompo will build and cache this version. |
| `--ruby-source` | Use a local Ruby source instead of downloading. Useful for custom Ruby builds. |
| `--no-cache` | Force a fresh Ruby build, ignoring any cached version. |
| `--no-stdlib` | Reduce binary size by excluding Ruby standard library. Only use if your app doesn't need stdlib. |
| `--no-gemfile` | Skip Gemfile processing and bundle install. Useful when your project doesn't use Bundler. |
| `--local-vfs-path` | Use a local kompo-vfs build instead of Homebrew installation. Useful for development. |
| `--clean` | Remove cached Ruby builds. Use `--clean=all` to remove all versions. |
| `--dynamic-libs` | Keep specified libraries dynamically linked instead of resolving to static `.a` paths. Pass a comma-separated list of library names without the `-l` prefix (e.g., `--dynamic-libs=ssl,crypto`). By default, kompo replaces `-l` flags with full paths to `.a` files when available; this option overrides that for the listed libraries. |
| `--dry-run` | Show the final compile command without executing it. Useful for debugging build issues. |
| `--progress` | Progress display mode: `simple` (default, TTY only), `log` (plain text for CI), `tree` (tree view), `none` (disable). |
| `--init` | Generate a default `.kompoignore` file in the current directory. |
| `-t, --tree` | Display the task dependency graph and exit without building. |
| `-v, --version` | Display the kompo version and exit. |

### Examples

```sh
# Basic usage - pack main.rb and lib/ directory
$ kompo main.rb lib/

# Specify entry point and output directory
$ kompo -e app.rb -o ./dist src/ config/

# Use a specific Ruby version
$ kompo --ruby-version=3.3.0 main.rb

# Development: use local kompo-vfs
$ kompo --local-vfs-path=/path/to/kompo-vfs main.rb

# Keep OpenSSL dynamically linked (e.g., to use system OpenSSL)
$ kompo --dynamic-libs=ssl,crypto main.rb

# Clean all cached Ruby builds
$ kompo --clean=all
```

## .kompoignore

You can create a `.kompoignore` file in your project root to exclude files from the binary. This file follows the same syntax as `.gitignore`.

Use `kompo --init` to generate a default `.kompoignore` file with common patterns.

### File Filtering Behavior

Project files are included as-is. Use `.kompoignore` to exclude unwanted files.

Gem and standard library files are automatically filtered to exclude binary artifacts (`.so`, `.o`, `.exe`, etc.).

### Syntax

```gitignore
# Comments start with #
*.log           # Ignore all .log files
tmp/            # Ignore tmp directory
**/cache/       # Ignore cache directories at any depth
!important.log  # Negate pattern (don't ignore important.log)
spec/           # Ignore spec directory
test/           # Ignore test directory
node_modules/   # Ignore node_modules
```

### Supported Patterns

| Pattern | Description |
|---------|-------------|
| `*.log` | Glob pattern - matches all .log files |
| `tmp/` | Directory pattern - matches tmp directory and contents |
| `**/cache/` | Double star - matches cache at any depth |
| `!file` | Negation - excludes file from ignore list |
| `/config.yml` | Anchored - matches only at root level |

### Notes

- `.kompoignore` only affects project files, not Ruby standard library or gems
- Patterns are matched against paths relative to the project root
- Comments and empty lines are ignored

## Samples

Sample applications demonstrating various use cases are available in the [samples](./samples) directory:

* [hello](./samples/hello)
  * Simple hello world script.
* [native_gems](./samples/native_gems)
  * Demonstrates native extension gems (nokogiri, sqlite3, and msgpack).
* [sinatra_and_sqlite](./samples/sinatra_and_sqlite)
  * Simple Sinatra app with SQLite3.
* [rails](./samples/rails/sample)
  * Simple Rails application.

## Development

To install this gem onto your local machine, run `bundle exec rake install`. To release a new version, update the version number in `version.rb`, and then run `bundle exec rake release`, which will create a git tag for the version, push git commits and the created tag, and push the `.gem` file to [rubygems.org](https://rubygems.org).

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/ahogappa/kompo.
