require "tmpdir"

module SureExtensions
  ROOT = Pathname.new(ENV.fetch("SURE_EXTENSIONS_ROOT", "/opt/sure-extensions"))

  def self.view_dir
    path = Pathname.new(Dir.mktmpdir("sure-extensions-"))
    owner = Process.pid
    at_exit do
      FileUtils.remove_entry_secure(path.to_s, true) if owner == Process.pid
    end
    path
  end
  VIEWS = ROOT.join("views").to_s

  def self.enabled?(name)
    ENV
      .fetch("SURE_EXTENSIONS", "spread,activity,xirr")
      .split(",")
      .map(&:strip)
      .include?(name)
  end
end

%w[
  periods
  queries
  headings
  amortisation
  report
  flows
  sure_dashboard
].each { |file| require SureExtensions::ROOT.join("lib", file).to_s }

I18n.load_path << SureExtensions::ROOT.join("dashboard.en.yml").to_s
Rails.application.config.to_prepare do
  SureSpread.install if SureExtensions.enabled?("spread")
  SureDashboard.install
end
