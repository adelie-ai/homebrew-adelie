# frozen_string_literal: true

# GTK4 desktop client for the Adelie assistant.
#
# On Linux the default build uses GTK4 + WebKitGTK 6.0 (embedded web view), the
# D-Bus transport, and the XDG settings portal. On macOS, WebKitGTK 6.0 and the
# D-Bus transport are unavailable, so we build the crate's `--no-default-features`
# fallback: GTK4 only, with a Label-based view and the WebSocket transport.
#
# The upstream Cargo.toml depends on sibling `../desktop-assistant` and
# `../voice` checkouts via path deps; since Homebrew builds each repo in
# isolation, we rewrite those to git deps tracking `main` before building.
# (Pre-release: trades reproducibility for "always latest" until we start
# tagging releases.)
class AdeleGtk < Formula
  desc "GTK4 desktop client for the Adelie desktop assistant"
  homepage "https://github.com/adelie-ai/adele-gtk"
  # Pre-release: no stable `url`/`revision`/`version` yet. The formula is
  # head-only — `brew install adele-gtk` always builds from the current main
  # tip of the gtk repo and the two sibling repos (see install below).
  license "AGPL-3.0-or-later"
  head "https://github.com/adelie-ai/adele-gtk.git", branch: "main"

  depends_on "cmake" => :build       # aws-lc-rs / ring crypto provider
  depends_on "pkg-config" => :build
  depends_on "rust" => :build

  depends_on "gtk4"
  # Silero VAD (transitive dep via adele-voice-vad-silero -> ort). On
  # x86_64-apple-darwin, `ort` 2.0-rc has no prebuilt download, so we link
  # against Homebrew's onnxruntime via ORT_LIB_LOCATION below.
  depends_on "onnxruntime"

  on_linux do
    # webkitgtk-6.0 (embedded web view) + D-Bus transport are the default-feature
    # build. webkitgtk itself is Linux-only in homebrew-core.
    depends_on "webkitgtk"
  end

  def install
    # Pre-release: track main on the sibling repos rather than pinning a SHA.
    # Trades reproducibility for "always latest", which is what we want until
    # we start tagging releases.
    da_branch = 'git = "https://github.com/adelie-ai/desktop-assistant.git"' \
                "\nbranch = \"main\""
    voice_branch = 'git = "https://github.com/adelie-ai/voice.git"' \
                   "\nbranch = \"main\""
    inreplace "Cargo.toml" do |s|
      s.gsub!('path = "../desktop-assistant/crates/client-common"', da_branch)
      s.gsub!('path = "../desktop-assistant/crates/api-model"', da_branch)
      s.gsub!('path = "../voice/crates/module"', voice_branch)
      s.gsub!('path = "../voice/crates/vad-silero"', voice_branch)
      s.gsub!('path = "../voice/crates/stt-whisper"', voice_branch)
      s.gsub!('path = "../voice/crates/client-voice"', voice_branch)
    end

    # macOS lacks WebKitGTK 6.0 and the D-Bus transport; build the crate's
    # `--no-default-features` fallback (GTK4 only, Label view, WebSocket transport).
    args = ["--root", prefix, "--path", "."]
    args << "--no-default-features" if OS.mac?

    # Point `ort` at Homebrew's onnxruntime instead of downloading prebuilts
    # (no x86_64-apple-darwin prebuilt exists for ort 2.0-rc). Homebrew ships
    # the dynamic lib (libonnxruntime.dylib) only, so opt into dynamic linking.
    ENV["ORT_LIB_LOCATION"] = Formula["onnxruntime"].opt_lib.to_s
    ENV["ORT_PREFER_DYNAMIC_LINK"] = "1"

    # Not --locked: rewriting the deps invalidates the committed lockfile, so let
    # cargo re-resolve against the git source.
    system "cargo", "install", *args

    # Desktop entry + icon are XDG (Linux) concepts; skip them on macOS.
    if OS.linux?
      if File.exist?("adele-gtk.desktop")
        inreplace "adele-gtk.desktop", %r{^Exec=.*$}, "Exec=#{opt_bin}/adele-gtk"
        (share/"applications").install "adele-gtk.desktop"
      end
      if File.exist?("assets/adele.png")
        (share/"icons/hicolor/512x512/apps").install "assets/adele.png" => "adele-gtk.png"
      end
    end
  end

  def caveats
    if OS.mac?
      <<~EOS
        Launch with: adele-gtk

        Built without WebKitGTK 6.0 / D-Bus (unavailable on macOS): the UI uses the
        Label-based fallback view and connects to the daemon over WebSocket only.
        Point it at a running adelie-daemon with --ws-url (or ADELIE_GTK_WS_URL).
      EOS
    else
      <<~EOS
        Launch with: adele-gtk
        Needs a running adelie-daemon (D-Bus / WebSocket transport).

        If `brew install webkitgtk` is unavailable on your distro, install the
        system WebKitGTK 6.0 dev package instead (e.g. webkitgtk-6.0 on Arch,
        libwebkitgtk-6.0-dev on Debian/Ubuntu) and re-run the build.
      EOS
    end
  end

  test do
    assert_match "adele-gtk", shell_output("#{bin}/adele-gtk --help 2>&1")
  end
end
