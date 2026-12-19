unless ENV["SURE_EXTENSIONS_TEST_DB"].present? &&
         ActiveRecord::Base.connection.current_database ==
           ENV["SURE_EXTENSIONS_TEST_DB"]
  raise "Use a disposable database"
end
ActiveJob::Base.queue_adapter = :test
Rails.cache = ActiveSupport::Cache::MemoryStore.new
ActiveRecord::Base.transaction do
  user = User.find_by!(email: ENV.fetch("SURE_EXTENSIONS_TEST_USER"))
  Current.session = user.sessions.create!
  family = user.family
  currency = family.currency
  account =
    family.accounts.create!(
      owner: user,
      accountable: Depository.new(subtype: "checking"),
      name: "Extension test account",
      balance: 0,
      currency: currency
    )
  category =
    family.categories.create!(
      name: "Test #{SecureRandom.hex(5)}",
      color: "#22c55e"
    )
  day = Date.current - 10
  entry =
    account.entries.create!(
      entryable: Transaction.new(category: category),
      date: day,
      name: "Test charge",
      amount: 10,
      currency: currency,
      notes: "@spread(3)"
    )
  periods = SureSpread::Periods.for(user)
  raise "No coverage" unless periods.ranges.fetch(entry.id) == (day..day + 2)
  scope = family.transactions.visible.where(entries: { account_id: account.id })
  calculate = ->(range) do
    statement = family.income_statement(user: user)
    statement.totals(
      transactions_scope: scope.where(entries: { date: range }),
      date_range: range
    )
  end
  window = (day + 1)..(day + 2)
  raise "Cash leaked" unless calculate.call(window).expense_money.amount.zero?
  SureSpread::Context.set(periods: periods, carries: {}) do
    part = calculate.call(window)
    unless part.expense_money.amount ==
             periods.portion(entry.id, entry.amount, window) &&
             part.transactions_count == 1
      raise "Wrong overlap"
    end
    unless calculate.call(day..day + 2).expense_money.amount == 10
      raise "Wrong total"
    end
    report = ReportsController.new
    report.params =
      ActionController::Parameters.new(
        filter_date_start: (day + 1).iso8601,
        filter_account_id: account.id
      )
    report.instance_variable_set(
      :@period,
      Period.custom(start_date: day, end_date: day + 2)
    )
    report.instance_variable_set(:@start_date, day)
    report.instance_variable_set(:@end_date, day + 2)
    rows =
      report.send(
        :report_transactions_scope,
        excluded_kinds: family.analytics_excluded_kinds
      )
    unless rows.sole.entry.id == entry.id
      raise "Report lost overlapping payment"
    end
    unless report.send(:report_amount_converter, currency).call(entry) ==
             part.expense_money.amount
      raise "Report valuation"
    end
    unless report.send(:build_biggest_expenses, 5).empty?
      raise "Cash ranking changed"
    end
  end
  unless calculate.call(window).expense_money.amount.zero?
    raise "Context leaked"
  end
  month = Date.current.beginning_of_month << 3
  account.entries.create!(
    entryable: Transaction.new(category: category),
    name: "Coverage test",
    amount: 12,
    currency: currency,
    date: month.end_of_month,
    notes: "@spread(2)"
  )
  items =
    [month, month.next_month].map do |start|
      budget =
        family.budgets.create!(
          user: user,
          start_date: start,
          end_date: start.end_of_month,
          currency: currency,
          budgeted_spending: 100
        )
      budget.budget_categories.create!(
        category: category,
        currency: currency,
        budgeted_spending: 100,
        rollover_enabled: true
      )
    end
  calculator = Budget::RolloverCalculator.new(family: family, user: user)
  calculator.recompute!
  raise "Cash rollover" unless items.last.reload.rolled_over_amount == 88
  SureSpread::Context.set(
    periods: SureSpread::Periods.for(user),
    carries: {
    }
  ) do
    raise "Projected rollover" unless items.last.rolled_over_amount == 94
    calculator.recompute!
  end
  unless items.last.reload.rolled_over_amount == 88
    raise "Stored rollover changed"
  end
  fund =
    family.accounts.create!(
      owner: user,
      accountable: Investment.new(subtype: "super"),
      name: "Test retirement",
      currency: currency,
      balance: 110
    )
  [
    ["Employer contribution", -120],
    ["Contribution tax", 20],
    ["Insurance", 5]
  ].each do |name, amount|
    fund.entries.create!(
      entryable: Transaction.new,
      name: name,
      amount: amount,
      currency: currency,
      date: Date.current - 365,
      excluded: true
    )
  end
  row = SureXirr::Report.new([fund], Date.current, currency).rows.sole
  raise "Super return" unless row[:main].round(2) == 10
  raise ActiveRecord::Rollback
end
puts "Integration checks passed"
