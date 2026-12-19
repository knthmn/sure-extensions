require "tmpdir"

module SureSpread
  module Headings
    SECTIONS = %w[
      cashflow_sankey
      money_flow
      spending_trend
      outflows_donut
      cashflow_donut
      trends_insights
      spending_vs_normal
      transactions_breakdown
    ].freeze

    def spread_marker(section = nil)
      return unless Context.periods && (!section || SECTIONS.include?(section))
      tag.span(
        icon("calendar-range", size: "sm"),
        title: t("sure_dashboard.amortised_amounts"),
        role: "img",
        aria: {
          label: t("sure_dashboard.amortised_amounts")
        },
        class: "inline-flex shrink-0 text-secondary",
        data: {
          spread_marker: true
        }
      )
    end

    TARGETS = {
      "pages/dashboard" => %r{<%= t\(section\[:title\]\) %>(?=\s*</h2>)},
      "shared/_reorderable_sections" =>
        %r{<%= t\(section\[:title\]\) %>(?=\s*</h2>)},
      "reports/_summary_dashboard" =>
        /<%= t\("reports\.summary\.(?:total_income|total_expenses|net_savings|budget_performance)"\) %>/,
      "reports/print" =>
        /<%= t\("reports\.print\.(?:summary|trends|spending)\.title"\) %>/,
      "plans/_budget_card" => /<%= t\("\.title"\) %>/,
      "budgets/show" => /<%= t\("budgets\.show\.categories\.title"\) %>/,
      "budgets/_budget_donut" => /<%= t\("\.spent"\) %>/,
      "budgets/_actuals_summary" => /<%= t\("\.(?:income|expenses)"\) %>/,
      "budgets/_budgeted_summary" =>
        /<%= t\("\.(?:earned|spent)", amount: format_money\(budget\.actual_\w+\)\) %>/
    }.freeze

    def self.views
      @views ||=
        begin
          root = SureExtensions.view_dir
          TARGETS.each do |path, pattern|
            file = "#{path}.html.erb"
            template = Rails.root.join("app/views", file)
            next unless template.file?
            source = template.read
            unless source.match?(pattern)
              Rails.logger.warn("Missing amortisation heading in #{file}")
              next
            end
            output = root.join(file)
            output.dirname.mkpath
            output.write(
              source.gsub(pattern) do |heading|
                marker =
                  (
                    if heading.include?("section[:title]")
                      "spread_marker(section[:key])"
                    else
                      "spread_marker"
                    end
                  )
                %(<% if (basis_icon = #{marker}) %><span class="inline-flex items-center gap-2"><span>#{heading}</span><%= basis_icon %></span><% else %>#{heading}<% end %>)
              end
            )
          end
          root.to_s
        end
    end
  end
end
