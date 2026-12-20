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
      Use the one-command installer to install or update the app:
        curl -fsSL https://raw.githubusercontent.com/PedValme/aqp-display/main/install.sh | bash

      brew upgrade does not update a copy in Applications.
      To copy the app by hand, remove the old copy first and use ditto with a fresh destination:
        ditto "#{opt_prefix}/AQP Display.app" "/Applications/AQP Display.app"
        open -a "/Applications/AQP Display.app"

      If needed, use "$HOME/Applications/AQP Display.app" in both commands.
    EOS
  end

  test do
    system bin/"aqp-display", "--help"
  end
end
