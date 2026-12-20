# Run scripts/update-formula.sh <version> after building the release assets.
# Copy the resulting build/release/aqp-display.rb into the tap.
class AqpDisplay < Formula
  desc "HiDPI scaling and monitor input switching for Apple Silicon Macs"
  homepage "https://github.com/PedValme/aqp-display"
  url "@RELEASE_URL@/aqp-display-cli-arm64.tar.gz"
  version "@VERSION@"
  sha256 "@CLI_SHA256@"
  license "MIT"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  resource "app" do
    url "@RELEASE_URL@/AQP-Display-app-arm64.tar.gz"
    sha256 "@APP_SHA256@"
  end

  def install
    bin.install "aqp-display"
    resource("app").stage do
      # Homebrew stages inside the archive's only top-level directory.
      (prefix/"AQP Display.app").install Pathname.pwd.children
    end
  end

  def caveats
    <<~EOS
      Copy the app to Applications and open it:
        cp -R "#{opt_prefix}/AQP Display.app" /Applications/
        open -a "/Applications/AQP Display.app"

      If needed, use "$HOME/Applications/" as the destination.
      Move any old copy out of Applications before copying an update.
    EOS
  end

  test do
    system bin/"aqp-display", "--help"
  end
end
