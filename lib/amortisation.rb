module SureSpread
  module Switch
    def update_preferences
      return super unless params.key?(:sure_spread_mode)
      value = params[:sure_spread_mode]
      return head :bad_request unless %w[cash amortised].include?(value)
      cookies.signed.permanent["sure_basis_#{Current.user.id}"] = {
        value: value,
        httponly: true,
        same_site: :lax,
        secure: request.ssl?
      }
      redirect_back fallback_location: root_path,
                    allow_other_host: false,
                    status: :see_other
    end
  end

  module Request
    def with_spread_view
      return yield unless Current.user && request.get?
      enabled = cookies.signed["sure_basis_#{Current.user.id}"] != "cash"
      data = enabled ? Periods.for(Current.user) : nil
      Context.set(
        periods: data,
        carries: {
        },
        show_switch: action_name != "print"
      ) { yield }
    end
  end

  module Notes
    def render(options = {}, locals = {}, &block)
      original = super
      return original unless options == "transactions/notes" && Current.user
      entry = locals[:entry]
      return original unless entry&.notes.to_s.match?(/@spread\(/i)
      data = SureSpread::Periods.for(Current.user)
      range = data.ranges[entry.id]
      return original unless range || data.issues.include?(entry.id)
      preview =
        render(
          partial: "sure_spread/preview",
          locals: {
            entry: entry,
            range: range,
            estimated: data.estimated.include?(entry.id)
          }
        )
      safe_join([original, preview])
    end
  end

  module Layout
    def _layout_for(*args, &block)
      body = super
      return body unless Context.show_switch
      if args.first == :head
        return(
          safe_join(
            [body, tag.meta(name: "turbo-cache-control", content: "no-cache")]
          )
        )
      end
      return body unless args.first == :system_alerts
      safe_join(
        [
          body,
          render(
            partial: "sure_spread/switch",
            locals: {
              periods: Context.periods
            }
          )
        ]
      )
    end
  end
end

def SureSpread.install
  IncomeStatement.prepend(SureSpread::StatementScope)
  PageCache.singleton_class.prepend(SureSpread::ReportCache)
  Budget.prepend(SureSpread::BudgetScope)
  TransactionsController.helper(SureSpread::Notes)
  TransactionsController.prepend_view_path(SureExtensions::VIEWS)
  [
    IncomeStatement::Totals,
    IncomeStatement::DailyExpenseTotals,
    IncomeStatement::FamilyStats,
    IncomeStatement::CategoryStats
  ].each do |klass|
    klass.prepend(SureSpread::Query) unless klass < SureSpread::Query
  end
  {
    IncomeStatement::Totals => SureSpread::Counts,
    IncomeStatement => SureSpread::Cache,
    ReportsController => SureSpread::Reports,
    Budget::RolloverCalculator => SureSpread::Rollover,
    BudgetCategory => SureSpread::Carry,
    PagesController => SureSpread::Switch
  }.each { |klass, mod| klass.prepend(mod) unless klass < mod }
  {
    PagesController => [:dashboard],
    CashFlowsController => [:show],
    ReportsController => %i[index print],
    PlansController => [:show],
    BudgetsController => [:show],
    BudgetCategoriesController => %i[show index]
  }.each do |controller, actions|
    next if controller < SureSpread::Request
    controller.include(SureSpread::Request)
    controller.around_action :with_spread_view, only: actions
    controller.helper(SureSpread::Layout, SureSpread::Headings)
    controller.prepend_view_path(SureSpread::Headings.views)
    controller.prepend_view_path(SureExtensions::VIEWS)
  end
end
