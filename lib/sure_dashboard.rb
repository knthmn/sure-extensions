module SureDashboard
  module Returns
    def dashboard_return(statement, as_of, profile, id, basis)
      @dashboard_returns ||=
        SureXirr::Report
          .new(
            statement.investment_accounts.to_a,
            as_of,
            Current.family.currency
          )
          .rows
          .index_by { |item| [item[:profile], item[:id]] }
      value = @dashboard_returns.dig([profile, id], basis)
      return tag.span("–", class: "text-secondary") unless value
      tag.span(
        number_to_percentage(value, precision: 2),
        class: value.negative? ? "text-destructive" : "text-success"
      )
    end
  end

  class Views
    def initialize
      @root = SureExtensions.view_dir
    end

    def modify(name, replacements)
      file = "#{name}.html.erb"
      source = Rails.root.join("app/views", file).read
      replacements.each do |before, after|
        unless source.sub!(before) { after }
          raise "Unexpected Sure template #{file}"
        end
      end
      target = @root.join(file)
      target.dirname.mkpath
      target.write(source)
    end

    def activity
      modify(
        "pages/dashboard/_outflows_donut",
        {
          'id="outflows-donut-section"' =>
            'id="period-<%= outflows_data[:side] %>-donut"',
          't("pages.dashboard.outflows_donut.total_outflows")' =>
            't("reports.summary.total_#{outflows_data[:side]}")'
        }
      )
      modify(
        "pages/dashboard/_cashflow_sankey_chart",
        {
          'data-controller="sankey-chart"' =>
            'data-controller="sankey-chart" data-sankey-chart-node-padding-value="32"'
        }
      )
      modify(
        "pages/dashboard/_cashflow_sankey",
        {
          'class="w-full h-96"' =>
            'class="w-full" style="height: <%= (sankey_data[:nodes].length * 24).clamp(440,820) %>px"'
        }
      )
      @root
        .join("pages/dashboard/_cashflow_sankey.html.erb")
        .open("a") do |io|
          io.puts "<%= render 'pages/dashboard/funding', sankey_data: sankey_data, period: period %>"
        end
      @root.to_s
    end

    def portfolio
      column =
        '<% table.with_column(header.call(t("portfolios.holdings.columns.unrealized")'
      modify("portfolios/_holdings", { column => <<~'ERB' + column })
        <% {local: 'XIRR Local', main: "XIRR #{Current.family.currency}"}.each do |basis,label| %>
          <% table.with_column(label, numeric: true, class: 'privacy-sensitive') do |row| %>
            <%= dashboard_return(statement, as_of, :security, row.security.id, basis) %>
          <% end %>
        <% end %>
      ERB

      modify(
        "portfolios/_accounts",
        {
          "truncate: true, focus_ring: true" =>
            "truncate: true, focus_ring: true, statement: statement, as_of: as_of"
        }
      )
      balance = "<%= format_money(account.balance_money) %>"
      modify(
        "accounts/_balance_card",
        {
          "focus_ring: false)" =>
            "focus_ring: false, statement: nil, as_of: nil)",
          balance => balance + <<~'ERB'
          <% if statement && account.accountable_type == 'Investment' && account.accountable.subtype == 'super' %>
            <span class="block text-right text-xs text-secondary">XIRR <%= dashboard_return(statement, as_of, :super, account.id, :main) %></span>
          <% end %>
        ERB
        }
      )
      @root.to_s
    end
  end
end

module SureDashboard
  def self.mount(feature, view)
    return unless SureExtensions.enabled?(feature)
    yield Views.new.public_send(view)
  rescue RuntimeError, Errno::ENOENT => error
    Rails.logger.warn("Sure extensions: disabling #{feature}: #{error.message}")
  end

  def self.install
    mount("activity", :activity) do |views|
      PagesController.prepend(Home)
      PagesController.prepend_view_path(SureExtensions::VIEWS)
      PagesController.prepend_view_path(views)
    end
    mount("xirr", :portfolio) do |views|
      PortfoliosController.helper(Returns)
      PortfoliosController.prepend_view_path(views)
    end
  end
end
