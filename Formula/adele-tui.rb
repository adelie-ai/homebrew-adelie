# frozen_string_literal: true

# Terminal (TUI) client for the Adelie assistant. Pure Rust, no native GUI deps,
# so it builds on both Linux and macOS. The installed binary is named `adele`.
#
# Pre-release: head-only, tracking main here AND on the sibling repos it
# path-deps (see below). Trades reproducibility for "always latest" until we
# start tagging releases.
#
# ## Why this formula stages sibling checkouts
#
# adele-tui's Cargo.toml path-deps THIRTEEN sibling repos (`../voice`,
# `../desktop-assistant`, `../mcp-core`, the built-in `*-mcp` servers, ...), and
# Homebrew builds each repo in isolation, so none of them resolve.
#
# The obvious fix — rewrite every `path = "../x"` to a git dep — is a trap. The
# Cargo.toml carries two `[patch]` sections whose own comments explain why they
# exist: they collapse `client-common` / `api-model` / `mcp-core` to a SINGLE
# source, because resolving one of them twice splits `SignalEvent` / `McpService`
# into two incompatible types and the build dies with E0308s that point nowhere
# near the cause. Rewriting the paths would fight those patches rather than
# satisfy them, and would break again on every sibling dep added.
#
# So instead we reproduce the layout the crate expects: stage each sibling next
# to the source and build with the path deps and `[patch]` blocks completely
# untouched. Same approach as the repo's own Dockerfile.fleet.
class AdeleTui < Formula
  desc "Terminal client for the Adelie desktop assistant"
  homepage "https://github.com/adelie-ai/adele-tui"
  license "AGPL-3.0-or-later"
  head "https://github.com/adelie-ai/adele-tui.git", branch: "main"

  depends_on "cmake" => :build # aws-lc-rs (rustls crypto provider) builds via cmake
  depends_on "rust" => :build
  # Silero VAD reaches ort (ONNX Runtime) via adele-voice-vad-silero. `ort` 2.0-rc
  # publishes no prebuilt for x86_64-apple-darwin, so link Homebrew's copy rather
  # than let the build script try to download one (see ENV in `install`).
  depends_on "onnxruntime"

  # The sibling checkouts, staged beside the source in `install`. Kept in step
  # with the `path = "../…"` deps in adele-tui's Cargo.toml — a new sibling dep
  # there needs a resource here, or the build fails with
  # "failed to read .../Cargo.toml".
  SIBLINGS = %w[
    client-ui-common
    desktop-assistant
    fileio-mcp
    geocode-mcp
    internet-radio-mcp
    mcp-core
    openstreetmap-mcp
    skills-mcp
    tasks-mcp
    terminal-mcp
    voice
    weather-forecast-mcp
    web-mcp
  ].freeze

  SIBLINGS.each do |repo|
    resource repo do
      url "https://github.com/adelie-ai/#{repo}.git", branch: "main"
    end
  end

  def install
    # Relocate the source one level down so its `../<sibling>` deps resolve to
    # paths INSIDE buildpath — staging to buildpath's parent would land outside
    # the build sandbox.
    src = buildpath/"adele-tui"
    src.mkpath
    (buildpath.children - [src]).each { |child| mv child, src }

    SIBLINGS.each { |repo| resource(repo).stage(buildpath/repo) }

    # Point `ort` at Homebrew's onnxruntime instead of a (nonexistent) prebuilt
    # download. Homebrew ships the dynamic library only, hence the dynamic-link
    # preference; both vars are read by ort-sys's build script.
    ENV["ORT_LIB_LOCATION"] = formula_opt_lib("onnxruntime").to_s
    ENV["ORT_PREFER_DYNAMIC_LINK"] = "1"

    cd src do
      # Not --locked: the committed lockfile was resolved against the
      # developer's own sibling checkouts, so let cargo re-resolve against the
      # staged ones.
      system "cargo", "install", "--root", prefix, "--path", "."
    end
  end

  def caveats
    <<~EOS
      Launch with: adele

      The client talks to a running adelie-daemon over its WebSocket/UDS (or, on
      Linux, D-Bus) transport. Install and start `adelie-daemon` separately.

      Voice input loads ONNX Runtime at runtime; the `onnxruntime` dependency
      installed alongside this formula provides it.
    EOS
  end

  test do
    # `adele --help` exits non-zero (clap treats it as an unexpected argument in
    # some builds), so assert on the output rather than the exit status.
    assert_match "adele", shell_output("#{bin}/adele --help 2>&1", 2)
  end
end
