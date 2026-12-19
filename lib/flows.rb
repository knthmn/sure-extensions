module SureDashboard
  class Funding
    def initialize(surplus, invested, currency, amortised)
      @surplus = surplus.round(2)
      @invested = invested.round(2)
      @change = @surplus - @invested
      @currency = currency
      @amortised = amortised
    end

    def graph
      green = "var(--color-success)"
      red = "var(--color-destructive)"
      teal = IncomeStatement::Sankey::INVESTED_COLOR
      gray = "var(--color-gray-500)"
      nodes = []
      links = []
      capacity = [@surplus.abs, @invested.abs, @change.abs].max
      add =
        lambda do |id, label, amount, color|
          next if amount.zero?
          nodes << {
            id: id,
            name: label,
            value: amount.abs.to_f,
            percentage: (amount.abs * 100 / capacity).round(1).to_f,
            color: color
          }
          nodes.size - 1
        end
      operating =
        add.call(
          "operating",
          @surplus.negative? ? "Deficit" : "Surplus",
          @surplus,
          @surplus.negative? ? red : green
        )
      investing =
        add.call(
          "investing",
          @invested.negative? ? "Withdrawn" : "Invested",
          @invested,
          teal
        )
      label =
        if @amortised
          @change.negative? ? "Net outflow" : "Net inflow"
        else
          @change.negative? ? "Existing cash" : "Cash increase"
        end
      balance = add.call("balance", label, @change, gray)
      sources, targets =
        [
          [operating, @surplus],
          [investing, -@invested],
          [balance, -@change]
        ].reject { |i, _| i.nil? }.partition { |_, v| v.positive? }
      sources
        .product(targets)
        .each do |(i, a), (j, b)|
          value = [a, -b].min
          links << {
            source: i,
            target: j,
            value: value.to_f,
            color: nodes[i][:color],
            percentage: (value * 100 / capacity).round(1).to_f
          }
        end
      {
        nodes: nodes,
        links: links,
        currency_symbol: Money::Currency.new(@currency).symbol
      }
    end
  end

  module Home
    private

    def dashboard_section_builders
      builders = super
      builders["outflows_donut"] = lambda do
        totals = dashboard_net_totals
        expenses = build_outflows_donut_data(totals)
        income = income_donut(totals)
        {
          key: "outflows_donut",
          title: "sure_dashboard.activity",
          partial: "pages/dashboard/activity",
          layout: section_layout("outflows_donut"),
          locals: {
            income: income,
            expenses: expenses,
            period: @period
          },
          visible:
            @accounts.any? &&
              [income, expenses].any? { |data| data[:categories].any? },
          collapsible: true
        }
      end
      builders
    end

    def hidden_dashboard_section(key)
      section = super
      section[:title] = "sure_dashboard.activity" if section &&
        key == "outflows_donut"
      section
    end

    def income_donut(totals)
      children =
        build_net_subcategories(
          dashboard_income_statement.expense_totals(period: @period),
          dashboard_income_statement.income_totals(period: @period)
        )
      items =
        totals.net_income_categories.flat_map do |parent|
          parts = children.fetch(parent.category.id, [])
          if parts.empty? ||
               parts.any? { |part| part[:net_direction] != :income }
            next [parent]
          end
          remainder = parent.total - parts.sum { |part| part[:total] }
          next [parent] if remainder.negative?
          rows =
            parts.map do |part|
              parent.with(
                category: part[:category],
                total: part[:total],
                weight: part[:total] * 100.to_d / totals.total_net_income
              )
            end
          if remainder.positive?
            rows << parent.with(
              total: remainder,
              weight: remainder * 100.to_d / totals.total_net_income
            )
          end
          rows
        end
      build_outflows_donut_data(
        totals.with(
          total_net_expense: totals.total_net_income,
          net_expense_categories: items
        )
      )
    end

    def build_cashflow_sankey_data(
      net_totals,
      income_totals,
      expense_totals,
      currency,
      invested_total: nil
    )
      chart =
        super(
          net_totals,
          income_totals,
          expense_totals,
          currency,
          invested_total: nil
        )
      center = chart[:nodes].index { |node| node[:id] == "cash_flow_node" }
      [
        [:income, net_totals.net_income_categories],
        [:expense, net_totals.net_expense_categories]
      ].each do |side, categories|
        values =
          categories.to_h do |ct|
            ["#{side}_#{ct.category.id || ct.category.name}", ct.total.to_f]
          end
        chart[:links].each do |link|
          next unless link[:source] == center || link[:target] == center
          index = link[:source] == center ? link[:target] : link[:source]
          value = values[chart[:nodes][index][:id]]
          link[:value] = value if value
        end
      end
      surplus =
        net_totals.total_net_income.round(2) -
          net_totals.total_net_expense.round(2)
      invested =
        invested_total.amount.round(2) - dashboard_withdrawals(currency)
      chart[:funding] = Funding.new(
        surplus,
        invested,
        currency,
        SureSpread::Context.periods.present?
      ).graph
      chart[:funding][:nodes].each do |node|
        node[:name] = I18n.t(
          "sure_dashboard.#{node[:name].parameterize(separator: "_")}"
        )
      end
      chart[:net_invested] = invested.to_f
      chart[:surplus] = surplus.to_f
      chart
    end

    def dashboard_withdrawals(currency)
      return 0.to_d if Current.family.investment_contributions_as_spending?
      accounts = dashboard_income_statement.eligible_accounts
      investments =
        accounts.where(accountable_type: %w[Investment Crypto]).pluck(:id)
      cash = accounts.where(accountable_type: "Depository").pluck(:id)
      outflows =
        Transaction
          .visible
          .excluding_pending
          .where(entries: { account_id: investments, excluded: false })
          .select(:id)
      incoming =
        Transfer
          .confirmed
          .where(outflow_transaction_id: outflows)
          .select(:inflow_transaction_id)
      rate =
        ExchangeRate.rate_sql(
          from: "entries.currency",
          to: ":target",
          on: "entries.date"
        )
      sql =
        Entry.sanitize_sql_array(
          ["ABS(entries.amount * #{rate})", { target: currency }]
        )
      Transaction
        .visible
        .excluding_pending
        .merge(Entry.excluding_scheduled)
        .in_period(@period)
        .where(id: incoming, entries: { account_id: cash, excluded: false })
        .sum(Arel.sql(sql))
        .to_d
        .round(2)
    end
  end
end
