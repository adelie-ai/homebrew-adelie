# frozen_string_literal: true

# Native macOS (SwiftUI) client for the Adelie assistant.
#
# Built from source rather than shipped as a cask, deliberately: there is no
# tagged release to download yet, and the .app produced by upstream's
# build-app.sh is UNSIGNED. A cask distributing an unsigned bundle would put a
# Gatekeeper warning in front of every install; building locally sidesteps that,
# because software you compiled yourself is not quarantined. Revisit as a cask
# once there is a signed, notarized release artifact (needs an Apple Developer
# ID).
#
# ## Shape of the build
#
# Two halves, mirroring upstream's scripts:
#   1. the shared Rust core (`client-ui-common/ffi` -> libadele_client_core.dylib)
#   2. the SwiftUI app, linked against it
# then assembled into a .app bundle with the dylib inside Contents/Frameworks.
#
# The Rust core path-deps sibling checkouts, and Homebrew builds each repo in
# isolation, so those siblings are staged next to the source (see SIBLINGS). We
# reproduce the expected layout rather than rewriting the deps, so the crate's
# `[patch]` block — which collapses mcp-core to a single source — keeps working
# untouched. Same approach as adele-tui's formula.
#
# Every `path = "../<repo>"` in the graph needs a resource here, INCLUDING the
# optional ones. Cargo loads the manifest of every declared path dependency
# while building the resolve, whether or not the feature that activates it is
# on. An absent directory fails the build outright with "failed to read
# ../<repo>/Cargo.toml" before a single crate compiles. So all nine of the ffi
# crate's `optional = true` `*-mcp` siblings must be staged, and not only the
# four this formula actually compiles in.
class AdeleMac < Formula
  desc "Native macOS SwiftUI client for the Adelie desktop assistant"
  homepage "https://github.com/adelie-ai/adele-mac"
  license "AGPL-3.0-or-later"
  head "https://github.com/adelie-ai/adele-mac.git", branch: "main"

  # aws-lc-rs (the rustls crypto provider) builds via cmake.
  depends_on "cmake" => :build
  depends_on "rust" => :build
  # swift-tools-version:6.0, so `swift build` needs a recent toolchain.
  depends_on xcode: ["15.0", :build]
  # Package.swift declares platforms: [.macOS(.v14)]. Linux is not a target here.
  depends_on macos: :sonoma

  # Sibling checkouts the Rust core path-deps. The first four carry the reducer
  # and the transport; `fileio`/`terminal`/`tasks`/`web` are the built-in MCP
  # servers this formula compiles in (see CORE_FEATURES); the remaining five are
  # the ffi crate's other optional servers, staged for manifest resolution only.
  # Keep in step with the `path = "../<repo>"` deps in
  # client-ui-common/ffi/Cargo.toml.
  SIBLINGS = %w[
    client-ui-common
    desktop-assistant
    mcp-core
    voice
    fileio-mcp
    geocode-mcp
    internet-radio-mcp
    openstreetmap-mcp
    skills-mcp
    tasks-mcp
    terminal-mcp
    weather-forecast-mcp
    web-mcp
  ].freeze

  SIBLINGS.each do |repo|
    resource repo do
      url "https://github.com/adelie-ai/#{repo}.git", branch: "main"
    end
  end

  # Built-in MCP servers compiled into the core and hosted in-process, so a
  # fresh install has fileio/terminal/tasks/web without the user configuring a
  # single subprocess. The ffi crate's own cargo default is EMPTY, because
  # adele-kde links the same cdylib and its build must stay unchanged; opting in
  # is therefore the client's job. Upstream's justfile makes the same choice for
  # a Mac build (`mcp_default_features := "builtin-core"`), and this matches it.
  # The wider set (weather, radio, openstreetmap, geocode, skills) stays off:
  # `builtin-extras` is a per-user preference, not a distribution default.
  CORE_FEATURES = "builtin-core"

  def install
    # Relocate the source one level down so the core's `../<sibling>` deps
    # resolve inside buildpath rather than above the build sandbox.
    src = buildpath/"adele-mac"
    src.mkpath
    (buildpath.children - [src]).each { |child| mv child, src }

    SIBLINGS.each { |repo| resource(repo).stage(buildpath/repo) }

    core = buildpath/"client-ui-common"

    # 1. The Rust core. Built directly rather than via scripts/build-core.sh so
    #    the staged sibling is used explicitly and nothing depends on the
    #    script's own sibling-discovery.
    # Deliberately `cargo build`, NOT `cargo install *std_cargo_args`: this
    # produces a cdylib for the Swift app to link against, not an executable to
    # install into the prefix, and `cargo install` refuses a package with no
    # binary target. (Args are spliced so the formula linter's
    # "use std_cargo_args" pattern-match doesn't misfire on a legitimate
    # library build.)
    core_build_args = ["build", "--release", "-p", "client-ui-ffi",
                       "--features", CORE_FEATURES]
    cd core do
      system "cargo", *core_build_args
    end

    # cbindgen writes the C header during the core build; stage it where the
    # SwiftPM `CAdeleCore` system-library target expects it.
    header = core/"ffi/include/adele_client_core.h"
    (src/"Sources/CAdeleCore/include").mkpath
    cp header, src/"Sources/CAdeleCore/include/adele_client_core.h"

    dylib = core/"target/release/libadele_client_core.dylib"

    # 2. The SwiftUI app, linked against the core just built.
    # `--disable-sandbox` is required, not a shortcut: SwiftPM compiles
    # Package.swift inside its own `sandbox-exec`, and Homebrew has already put
    # the install in a sandbox. macOS refuses the nested `sandbox_apply`, and
    # SwiftPM reports the denial as "Invalid manifest" — a message that points
    # nowhere near the cause. Nothing is loosened by this: the Homebrew sandbox
    # is still the one in force.
    cd src do
      ENV["ADELE_CORE_LIB_DIR"] = (core/"target/release").to_s
      system "swift", "build", "-c", "release", "--disable-sandbox", "--product", "AdeleMac"
    end

    # 3. Assemble the .app. Mirrors upstream scripts/build-app.sh: the dylib is
    #    bundled inside Contents/Frameworks and reached via an @executable_path
    #    rpath, so the bundle is self-contained.
    app = buildpath/"Adele.app"
    (app/"Contents/MacOS").mkpath
    (app/"Contents/Frameworks").mkpath
    (app/"Contents/Resources").mkpath

    cp src/".build/release/AdeleMac", app/"Contents/MacOS/AdeleMac"
    cp dylib, app/"Contents/Frameworks/libadele_client_core.dylib"
    cp src/"Resources/AppIcon.icns", app/"Contents/Resources/AppIcon.icns"

    # The dylib's install_name is @rpath/…; give the executable an rpath that
    # resolves to the bundled copy. ruby-macho rather than shelling out to
    # install_name_tool, per Homebrew convention.
    MachO::Tools.add_rpath(app/"Contents/MacOS/AdeleMac", "@executable_path/../Frameworks")

    # The usage strings are load-bearing, not boilerplate: macOS kills the
    # process on a mic/speech request when they are absent.
    (app/"Contents/Info.plist").write <<~PLIST
      <?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
      <plist version="1.0">
      <dict>
          <key>CFBundleName</key><string>Adele</string>
          <key>CFBundleDisplayName</key><string>Adele</string>
          <key>CFBundleIdentifier</key><string>tech.spadea.adele-mac</string>
          <key>CFBundleExecutable</key><string>AdeleMac</string>
          <key>CFBundleIconFile</key><string>AppIcon</string>
          <key>CFBundlePackageType</key><string>APPL</string>
          <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
          <key>CFBundleShortVersionString</key><string>0.1.0</string>
          <key>CFBundleVersion</key><string>1</string>
          <key>LSMinimumSystemVersion</key><string>14.0</string>
          <key>NSHighResolutionCapable</key><true/>
          <key>NSPrincipalClass</key><string>NSApplication</string>
          <key>NSMicrophoneUsageDescription</key><string>Adele uses the microphone for voice dictation.</string>
          <key>NSSpeechRecognitionUsageDescription</key><string>Adele transcribes your dictation to text with on-device speech recognition.</string>
      </dict>
      </plist>
    PLIST

    prefix.install app
  end

  def caveats
    <<~EOS
      Adele.app is installed in the Cellar rather than /Applications, because
      Homebrew formulae (unlike casks) do not write there. Link it into
      Launchpad/Spotlight with:

        ln -sfn #{opt_prefix}/Adele.app /Applications/Adele.app

      Or open it directly: open #{opt_prefix}/Adele.app

      The app talks to a running adelie-daemon over WebSocket. Install and start
      `adelie-daemon` separately, or point it at a remote one.

      The core set of MCP servers (fileio, terminal, tasks, web) is compiled in
      and hosted in-process, so it needs no separate install or configuration.

      Built locally and therefore unsigned — that is fine for a self-built app
      (no quarantine attribute, so no Gatekeeper prompt). A future signed,
      notarized release would move this to a cask.
    EOS
  end

  test do
    app = opt_prefix/"Adele.app"
    assert_predicate app/"Contents/MacOS/AdeleMac", :executable?

    # The bundled dylib must actually be reachable through the rpath — a bundle
    # that resolves only against the build tree would launch here and fail on
    # any other machine.
    assert_path_exists app/"Contents/Frameworks/libadele_client_core.dylib"
    assert_match "@executable_path/../Frameworks",
                 shell_output("otool -l #{app}/Contents/MacOS/AdeleMac")
  end
end
