# frozen_string_literal: true

# GTK4 desktop client for the Adelie assistant. Linux only.
#
# The build uses GTK4 + WebKitGTK 6.0 (embedded web view), the D-Bus transport,
# and the XDG settings portal. macOS has its own native client, `adele-mac`;
# this formula does not build there rather than offer a lesser GTK client
# alongside it.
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

  depends_on "cmake" => :build # aws-lc-rs / ring crypto provider
  depends_on "pkg-config" => :build
  depends_on "rust" => :build

  depends_on "gtk4"
  # macOS is served by the native `adele-mac` client, not by a reduced GTK
  # build. Declining the platform also keeps onnxruntime and its dependents off
  # a Mac, since this client is the only thing that reaches them there.
  depends_on :linux
  # Silero VAD and Kokoro TTS reach ort (ONNX Runtime) through the voice module,
  # and this client also path-deps adele-voice-vad-silero directly. Homebrew's
  # sandbox blocks ort-sys from downloading its own prebuilt, so the build links
  # Homebrew's copy via ORT_LIB_LOCATION below.
  depends_on "onnxruntime"
  # webkitgtk-6.0 (embedded web view) + D-Bus transport are the default-feature
  # build.
  depends_on "webkitgtk"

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

    args = ["--root", prefix, "--path", "."]

    # Point `ort` at Homebrew's onnxruntime instead of letting its build script
    # fetch a prebuilt, which the sandbox forbids. Homebrew ships the dynamic
    # library only, hence the dynamic-link preference.
    ENV["ORT_LIB_LOCATION"] = formula_opt_lib("onnxruntime").to_s
    ENV["ORT_PREFER_DYNAMIC_LINK"] = "1"

    # Not --locked: rewriting the deps invalidates the committed lockfile, so let
    # cargo re-resolve against the git source.
    system "cargo", "install", *args

    if File.exist?("adele-gtk.desktop")
      inreplace "adele-gtk.desktop", /^Exec=.*$/, "Exec=#{opt_bin}/adele-gtk"
      (share/"applications").install "adele-gtk.desktop"
    end
    return unless File.exist?("assets/adele.png")

    (share/"icons/hicolor/512x512/apps").install "assets/adele.png" => "adele-gtk.png"
  end

  def caveats
    <<~EOS
      Launch with: adele-gtk
      Needs a running adelie-daemon (D-Bus / WebSocket transport).

      If `brew install webkitgtk` is unavailable on your distro, install the
      system WebKitGTK 6.0 dev package instead (e.g. webkitgtk-6.0 on Arch,
      libwebkitgtk-6.0-dev on Debian/Ubuntu) and re-run the build.
    EOS
  end

  test do
    assert_match "adele-gtk", shell_output("#{bin}/adele-gtk --help 2>&1")
  end
end
