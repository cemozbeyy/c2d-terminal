# Homebrew cask for C2D Terminal (ADR-039). Lives in a personal tap first (e.g. cemozbeyy/homebrew-tap, file
# Casks/c2d-terminal.rb); homebrew-cask core wants a notarized app plus notability, so that comes later.
# Per release: bump `version`, paste the DMG digest from build/release/SHA256SUMS. Never use an unsigned build.
cask "c2d-terminal" do
  version "0.1.6"
  sha256 "14046636e1dede7ae1d3bfec73f5577821d0444939458f3033cc3d41ae9d4e0e"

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
