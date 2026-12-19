module SureXirr
  class Report
    CONTRIBUTION =
      /\b(?:(?:employer|award|member|personal|voluntary)(?: after[- ]tax)? contributions?|contributions? tax)\b/i

    def initialize(accounts, date, currency)
      @accounts =
        accounts.select { |account| account.accountable_type == "Investment" }
      @date = date
      @currency = currency
      @rates = {}
    end

    def rows
      funds, brokers =
        @accounts.partition { |account| account.accountable.subtype == "super" }
      security_rows(brokers.map(&:id)) +
        funds.filter_map { |account| super_row(account) }
    end

    private

    def entries(ids)
      Entry
        .where(account_id: ids, date: ..@date)
        .excluding_split_parents
        .excluding_pending
    end

    def security_rows(ids)
      holdings =
        Holding
          .where(account_id: ids, date: @date)
          .where("qty > 0")
          .group_by(&:security_id)
      return [] if holdings.empty?
      scope = entries(ids)
      trades =
        scope
          .where(entryable_type: "Trade")
          .includes(:entryable)
          .group_by { |entry| entry.entryable.security_id }
      labels =
        Portfolio::FlowClassifier::INCOME_LABELS +
          Portfolio::FlowClassifier::FEE_LABELS
      payments =
        scope
          .where(
            entryable_type: "Transaction",
            entryable_id: Transaction.where(investment_activity_label: labels)
          )
          .includes(:entryable)
          .group_by { |entry| entry.entryable.activity_security_id }
      prices =
        Security::Price
          .where(
            security_id: holdings.keys,
            carried_forward: false,
            date: ..@date
          )
          .select(
            "DISTINCT ON (security_id, currency) security_id, currency, price"
          )
          .order(:security_id, :currency, date: :desc)
          .index_by { |p| [p.security_id, p.currency] }
      holdings.filter_map do |id, positions|
        history = trades.fetch(id, [])
        quantity = positions.sum(&:qty)
        next unless history.sum { |entry| entry.entryable.qty } == quantity
        currencies = positions.map(&:currency).uniq
        next unless currencies.one?
        currency = currencies.first
        price = prices[[id, currency]]&.price
        next unless price&.positive?
        flows =
          (history + payments.fetch(id, [])).map do |entry|
            [entry.date, -entry.amount, entry.currency]
          end
        flows << [@date, quantity * price, currency]
        row(id, flows, currency, :security)
      end
    end

    def super_row(account)
      flows =
        entries(account.id)
          .where(entryable_type: "Transaction")
          .includes(:entryable)
          .filter_map do |entry|
            tx = entry.entryable
            unless tx.kind.in?(%w[funds_movement investment_contribution]) ||
                     tx.investment_activity_label.in?(
                       %w[Contribution Withdrawal]
                     ) || entry.name.to_s.match?(CONTRIBUTION) ||
                     entry.notes.to_s.match?(CONTRIBUTION)
              next
            end
            [entry.date, entry.amount, entry.currency]
          end
      return if flows.empty?
      flows << [@date, account.balance, account.currency]
      row(account.id, flows, account.currency, :super)
    end

    def rate_on(rates, date)
      return if rates.empty?
      index = rates.bsearch_index { |day, _| day > date } || rates.length
      rates[[0, index - 1].max].last
    end

    def rate(flows, currency)
      converted =
        flows
          .group_by(&:first)
          .sort
          .map do |date, entries|
            total =
              entries.sum do |_, amount, from|
                next amount if from == currency
                rates =
                  @rates[[from, currency]] ||= ExchangeRate
                    .where(
                      from_currency: from,
                      to_currency: currency,
                      date: ..@date
                    )
                    .order(:date)
                    .pluck(:date, :rate)
                fx = rate_on(rates, date)
                return unless ExchangeRate.valid_rate?(fx)
                amount * fx
              end
            [date, total]
          end
      engine = Portfolio::Xirr.new(converted)
      if engine.ambiguous?
        cumulative = 0.to_d
        unless converted[0...-1].all? { |_, amount|
                 (cumulative += amount).negative?
               } && converted.sum(&:last).positive?
          return
        end
      end
      result = Portfolio::Xirr.rate_or_nil(converted)
      result * 100 if result&.finite?
    end

    def row(id, flows, currency, profile)
      main = rate(flows, @currency)
      {
        id: id,
        main: main,
        local: currency == @currency ? main : rate(flows, currency),
        profile: profile
      }
    end
  end
end
