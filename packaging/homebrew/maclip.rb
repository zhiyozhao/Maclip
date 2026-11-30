cask "maclip" do
  version "1.0.0"
  # Draft: replace with the checksum of the final signed release DMG.
  sha256 "REPLACE_WITH_RELEASE_DMG_SHA256"

  url "https://github.com/zhiyozhao/Maclip/releases/download/v#{version}/Maclip-#{version}.dmg"
  name "Maclip"
  desc "Keyboard-first local clipboard history for macOS"
  homepage "https://zhiyozhao.github.io/Maclip/"

  app "Maclip.app"
  uninstall quit: "com.zhiyozhao.maclip"

  postflight do
    system_command "/usr/bin/xattr", args: ["-cr", "#{appdir}/Maclip.app"]
  end

  zap trash: [
    "~/Library/Application Support/MacClip",
    "~/Library/Preferences/com.zhiyozhao.maclip.plist",
  ]
end
