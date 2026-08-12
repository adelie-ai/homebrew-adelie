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
  # Silero VAD and Kokoro TTS reach ort (ONNX Runtime) via the voice module.
  # Homebrew's build sandbox blocks ort-sys from downloading its own prebuilt, so
  # the build links Homebrew's copy instead (see ENV in `install`).
  #
  # Intel macOS is the exception, and needs it nowhere: adele-tui declines both
  # ONNX backends on x86_64-apple-darwin, because `ort` 2.0-rc publishes no
  # prebuilt for that target (adelie-ai/adele-tui#172). Nothing there resolves
  # `ort`, so requiring the library would install it to be ignored.
  on_macos do
    on_arm do
      depends_on "onnxruntime"
    end
  end
  on_linux do
    depends_on "onnxruntime"
  end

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

    # Point `ort` at Homebrew's onnxruntime instead of letting its build script
    # fetch a prebuilt, which the sandbox forbids. Homebrew ships the dynamic
    # library only, hence the dynamic-link preference; both vars are read by
    # ort-sys's build script.
    #
    # Skipped on Intel macOS, which resolves no `ort` to configure and, per the
    # dependency block above, has no onnxruntime formula to point at.
    if OS.mac? && Hardware::CPU.intel?
      odebug "Intel macOS: no ort in the graph, leaving ORT_* unset"
    else
      ENV["ORT_LIB_LOCATION"] = formula_opt_lib("onnxruntime").to_s
      ENV["ORT_PREFER_DYNAMIC_LINK"] = "1"
    end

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

      In-app voice input loads ONNX Runtime at runtime; the `onnxruntime`
      dependency installed alongside this formula provides it.

      On an Intel Mac there is no in-app voice input: its speech endpointer
      needs ONNX Runtime, which publishes no build for that architecture. Reply
      playback works, and dictation still works through a running voice daemon.
      Apple Silicon and Linux are unaffected.
    EOS
  end

  test do
    # `--help` exits 0. The second argument to `shell_output` is the status it
    # asserts, not a hint, so pinning the wrong one fails the test whatever the
    # binary prints. stderr is folded in because the client warns there when no
    # Secret Service is reachable, which is every macOS machine.
    assert_match "adele", shell_output("#{bin}/adele --help 2>&1")
  end
end
