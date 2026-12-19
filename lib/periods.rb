module SureSpread
  class Periods
    MAX = 3660
    KEY = /[a-z0-9][a-z0-9_.-]{0,79}/i
    attr_reader :ranges, :issues, :estimated

    def initialize(rows)
      @ranges = {}
      @issues = []
      @estimated = []
      @groups = Hash.new { |h, k| h[k] = [] }
      @links = Hash.new { |h, k| h[k] = [] }
      @references = {}
      rows.each { |id, date, notes| parse(id, date, notes) }
      @groups.each { |(direction, _), group| resolve_group(direction, group) }
      @references.each do |id, key|
        ids = @links[key]
        target = ids.first
        assign(id, ids.one? && ranges[target], estimated.include?(target))
      end
    end

    def self.for(user, accounts: user.finance_accounts)
      scope =
        user
          .family
          .transactions
          .visible
          .excluding_pending
          .merge(Entry.excluding_scheduled)
          .where(
            entries: {
              account_id: accounts.included_in_reports.select(:id),
              excluded: false
            }
          )
          .where("entries.notes ILIKE '%@spread(%'")
          .where.not(
            kind:
              Transaction::BUDGET_EXCLUDED_KINDS +
                %w[investment_contribution loan_payment]
          )
      new(scope.pluck("entries.id", "entries.date", "entries.notes"))
    end

    def digest
      @digest ||=
        Digest::SHA256.hexdigest(
          [
            Date.current,
            ranges.sort_by(&:first).map { |id, r| [id, r.begin, r.end] }
          ].to_json
        )
    end

    def overlap_ids(period)
      return [] if period.begin > period.end
      ranges.filter_map do |id, range|
        id if range.begin <= period.end && range.end >= period.begin
      end
    end

    def portion(id, amount, period)
      range = ranges[id]
      return amount unless range
      days = (range.end - range.begin).to_i + 1
      cumulative = ->(date) do
        (amount * (date - range.begin + 1).to_i.clamp(0, days) / days).round(2)
      end
      cumulative.call(period.end) - cumulative.call(period.begin - 1)
    end

    private

    def parse(id, date, notes)
      specs = notes.scan(/@spread\(([^()\n]*)\)/i).flatten
      return assign(id, nil) unless specs.one?
      spec = specs.first.strip.downcase
      if (match = /\Aref:(#{KEY})\z/.match(spec))
        @references[id] = match[1]
        return
      end
      notes
        .scan(/@spread-id\((#{KEY})\)/i)
        .flatten
        .each { |k| @links[k.downcase] << id }
      case spec
      when /\A(forward|backward):(#{KEY})(?:,\s*(\d{1,4}[dmy]?))?\z/
        direction, key, token = $1, $2, $3
        if token && !duration(date, token, direction == "backward")
          return assign(id, nil)
        end
        @groups[[direction, key]] << [id, date, token]
      when /\A(\d{4}-\d\d-\d\d),\s*(\d{4}-\d\d-\d\d)\z/
        first, last = $1, $2
        assign(id, Date.iso8601(first)..Date.iso8601(last))
      else
        assign(id, duration(date, spec, false))
      end
    rescue Date::Error, ArgumentError
      assign(id, nil)
    end

    def duration(date, token, backward)
      match = /\A([1-9]\d{0,3})([dmy]?)\z/.match(token.to_s)
      return unless match
      n = match[1].to_i
      anchor = backward ? date + 1 : date
      step = backward ? -n : n
      other =
        case match[2]
        when "m"
          anchor >> step
        when "y"
          anchor >> (12 * step)
        else
          anchor + step
        end
      backward ? (other..date) : (date..other - 1)
    end

    def assign(id, range, estimate = false)
      if range && range.begin.year.between?(1900, 9999) &&
           range.end.year.between?(1900, 9999) &&
           (range.end - range.begin).between?(0, MAX - 1)
        ranges[id] = range
        estimated << id if estimate
      else
        issues << id
      end
    end

    def resolve_group(direction, group)
      dates = group.map { |_, date, _| date }.uniq.sort
      gaps =
        dates
          .each_cons(2)
          .map { |a, b| (b - a).to_i }
          .select { |n| n <= MAX }
          .sort
      median =
        (
          (gaps[(gaps.size - 1) / 2] + gaps[gaps.size / 2]) / 2.0
        ).round if gaps.any?
      back = direction == "backward"
      group.each do |id, date, fallback|
        index = dates.bsearch_index { |d| d >= date }
        adjacent =
          back ? (dates[index - 1] if index.positive?) : dates[index + 1]
        expected = duration(date, fallback || median, back)
        limit =
          (
            if expected
              [((expected.end - expected.begin + 1) * 3).to_i, MAX].min
            else
              MAX
            end
          )
        if adjacent && (date - adjacent).abs <= limit
          assign(id, back ? (adjacent + 1..date) : (date..adjacent - 1))
        else
          assign(id, expected, true)
        end
      end
    end
  end
end
