# Homebrew cask for C2D Terminal (ADR-039). Lives in a personal tap first (e.g. cemozbeyy/homebrew-tap, file
# Casks/c2d-terminal.rb); homebrew-cask core wants a notarized app plus notability, so that comes later.
# Per release: bump `version`, paste the DMG digest from build/release/SHA256SUMS. Never use an unsigned build.
cask "c2d-terminal" do
  version "0.1.0"
  sha256 "c397ad6645bbd59904bd37c1d4291373fe02785632fe22f56def4965a93327af"

  url "https://github.com/cemozbeyy/c2d-terminal/releases/download/v#{version}/C2DTerminal-#{version}.dmg"
  name "C2D Terminal"
  desc "Terminal and workspace for running and reviewing Claude Code sessions"
  homepage "https://c2dterminal.com/"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "C2DTerminal.app"

  zap trash: [
    "~/Library/Application Support/C2D Terminal",
    "~/Library/Caches/works.c2d.terminal",
    "~/Library/Preferences/works.c2d.terminal.plist",
    "~/Library/Saved Application State/works.c2d.terminal.savedState",
  ]
end
