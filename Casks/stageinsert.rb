cask "stageinsert" do
  version "1.0.0"
  sha256 :no_check

  url "https://github.com/coldmoth/StageInsert/releases/download/v#{version}/StageInsert-#{version}-arm64.dmg"
  name "StageInsert"
  desc "Low-latency AU and VST3 live audio insert host"
  homepage "https://github.com/coldmoth/StageInsert"

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "StageInsert.app"

  zap trash: [
    "~/Library/Application Support/StageInsert",
    "~/Library/Preferences/org.stageinsert.StageInsert.plist",
  ]

  caveats <<~EOS
    StageInsert is ad-hoc signed without an Apple Developer ID.
    For a trusted download, install with `brew install --no-quarantine stageinsert`
    or run `xattr -cr /Applications/StageInsert.app` before first launch.
  EOS
end
