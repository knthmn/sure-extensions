module SureSpread
  class Context < ActiveSupport::CurrentAttributes
    attribute :periods, :carries, :show_switch, :scopes

    def self.for_accounts(accounts)
      return yield unless periods && accounts
      self.scopes ||= {}
      data =
        scopes[accounts.to_sql] ||= Periods.for(
          Current.user,
          accounts: accounts
        )
      set(periods: data) { yield }
    end
  end

  module BudgetScope
    private

    def income_statement
      super.tap do |statement|
        statement.spread_accounts = income_statement_accounts
      end
    end
  end

  module StatementScope
    attr_writer :spread_accounts

    %i[
      net_category_totals
      expense_totals
      income_totals
      bill_expense_totals
      median_expense
      avg_expense
      median_income
    ].each do |name|
      define_method(name) do |*args, **options|
        Context.for_accounts(@spread_accounts) { super(*args, **options) }
      end
    end
  end

  module Query
    def initialize(...)
      super
      @spreads = Context.periods
      return unless @spreads && @spreads.ranges.any?
      return unless @transactions_scope && @date_range
      ids = @spreads.overlap_ids(@date_range)
      scope = @transactions_scope.unscope(where: :date)
      @transactions_scope =
        scope.where(entries: { date: @date_range }).or(
          scope.where(entries: { id: ids })
        )
    end

    private

    def entries_join_sql(t)
      return super unless @spreads && @spreads.ranges.any?
      rows =
        @spreads
          .ranges
          .map do |id, interval|
            "(CAST(#{Entry.connection.quote(id)} AS uuid), DATE '#{interval.begin.iso8601}', #{(interval.end - interval.begin).to_i + 1})"
          end
          .join(",")
      lo =
        (
          if @date_range
            "GREATEST(0, CAST(:start_date AS date) - plan.start_on)"
          else
            "0"
          end
        )
      hi =
        (
          if @date_range
            "LEAST(CAST(:end_date AS date), CAST(:today AS date))"
          else
            "CAST(:today AS date)"
          end
        )
      <<~SQL
        JOIN entries payment ON payment.entryable_id = #{t}.id AND payment.entryable_type = 'Transaction'
        LEFT JOIN (VALUES #{rows}) AS spread(id, start_on, days) ON spread.id = payment.id
        CROSS JOIN LATERAL (SELECT COALESCE(spread.start_on, payment.date) AS start_on, COALESCE(spread.days, 1) AS days) plan
        CROSS JOIN LATERAL generate_series(#{lo}, LEAST(plan.days - 1, #{hi} - plan.start_on)) AS offsets(n)
        CROSS JOIN LATERAL (
          SELECT payment.id, payment.account_id, payment.excluded, payment.currency, payment.date AS paid_on,
            plan.start_on + offsets.n AS date,
            CASE WHEN spread.id IS NULL THEN payment.amount ELSE
              round(payment.amount * (offsets.n+1) / plan.days, 2) - round(payment.amount * offsets.n / plan.days, 2)
            END AS amount
        ) ae
      SQL
    end

    def converted_amount_sql(t)
      sql = super
      @spreads && @spreads.ranges.any? ? sql.gsub("ae.date", "ae.paid_on") : sql
    end
  end

  module Counts
    private

    def query_sql
      sql = super
      @spreads ? sql.gsub("COUNT(ae.id)", "COUNT(DISTINCT ae.id)") : sql
    end
  end

  module Cache
    private

    def cache_freshness_key
      Context.periods ? [*super, "spread-v1", Context.periods.digest] : super
    end
  end

  module Reports
    private

    def report_body_cache_key
      return super unless Context.periods
      "#{super}/spread-v3"
    end

    def report_body_version
      return super unless Context.periods
      Digest::SHA256.hexdigest([super, Context.periods.digest].join("/"))
    end

    def spread_window
      start_date = [
        @period.start_date,
        parse_date_param(:filter_date_start)
      ].compact.max
      end_date = [
        @period.end_date,
        parse_date_param(:filter_date_end)
      ].compact.min
      start_date..end_date
    end

    def report_transactions_scope(excluded_kinds:)
      return super unless Context.periods && Context.periods.ranges.any?
      period = spread_window
      return super.none if period.begin > period.end
      filters = params
      begin
        self.params = filters.except(:filter_date_start, :filter_date_end)
        scope = super
      ensure
        self.params = filters
      end
      ranges = Context.periods.ranges
      ids =
        Context.periods.overlap_ids(
          period.begin..[period.end, Date.current].min
        )
      scope = scope.unscope(where: :date)
      scope
        .where(entries: { date: period })
        .where.not(entries: { id: ranges.keys })
        .or(scope.where(entries: { id: ids }))
    end

    def report_amount_converter(currency)
      convert = super
      return convert unless Context.periods
      window = spread_window
      period = window.begin..[window.end, Date.current].min
      lambda do |entry|
        value = convert.call(entry)
        if value && !entry.amount.zero? && Context.periods.ranges.key?(entry.id)
          value * Context.periods.portion(entry.id, entry.amount.abs, period) /
            entry.amount.abs
        else
          value
        end
      end
    end

    def build_biggest_expenses(limit)
      Context.set(periods: nil) { super(limit) }
    end
  end

  module ReportCache
    def serve(key, version:, family:, user:, refresh: false, **options, &block)
      if Context.periods && key.to_s.end_with?("/spread-v3")
        refresh ||= !current?(key, version: version, family: family, user: user)
      end
      super(
        key,
        version: version,
        family: family,
        user: user,
        refresh: refresh,
        **options,
        &block
      )
    end
  end

  module Rollover
    def recompute!
      return super unless Context.periods
      Context.set(periods: nil) { super }
    end

    def spread_amounts
      from = first_relevant_budget_date
      return {} unless from
      result = {}
      carry = {}
      chain(from).each do |budget|
        budget.income_statement_accounts = household_account_scope if user.nil?
        children = ring_fenced_children_by_parent(budget)
        following = {}
        budget.budget_categories.each do |item|
          next if item.inherits_parent_budget? || !item.rollover_enabled?
          incoming = incoming_carry(carry, item)
          result[item.id] = incoming
          outgoing =
            leftover_for(
              budget,
              item,
              incoming,
              children[item.category_id] || []
            )
          following[item.category_id] = [outgoing, item.currency]
        end
        carry = following
      end
      result
    end
  end

  module Carry
    def rolled_over_amount
      return super unless Context.periods && id
      return 0.to_d unless rollover_enabled?
      Context.carries ||= {}
      key = [budget.family_id, budget.user_id]
      values =
        Context.carries[key] ||= Budget::RolloverCalculator.new(
          family: budget.family,
          user: budget.user
        ).spread_amounts
      values.fetch(id, 0.to_d)
    end
  end
end
