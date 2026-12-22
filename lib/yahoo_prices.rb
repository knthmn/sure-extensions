module SureYahooPrices
  USER_AGENT = "Mozilla/5.0"
  SUFFIXES = { "XASX" => ".AX" }.freeze
  CLOSE_DELAY = 30 * 60

  def self.closed_sessions(data, now: Time.now)
    chart = data.dig("chart", "result", 0)
    return data unless chart
    unless %w[EQUITY ETF MUTUALFUND].include?(
             chart.dig("meta", "instrumentType")
           )
      return data
    end
    session = chart.dig("meta", "currentTradingPeriod", "regular")
    return data unless session && session["start"] && session["end"]
    return data if now.to_i >= session["end"] + CLOSE_DELAY

    closes = chart.dig("indicators", "quote", 0, "close")
    return data unless closes
    chart["timestamp"].to_a.each_with_index do |stamp, index|
      closes[index] = nil if stamp >= session["start"]
    end
    data
  end

  def self.install
    return if Provider::YahooFinance < Requests
    Provider::YahooFinance.prepend(Requests)
  end

  module Requests
    private

    def random_user_agent
      ENV.fetch("YAHOO_FINANCE_USER_AGENT", USER_AGENT)
    end

    def normalize_symbol(symbol, exchange_operating_mic)
      result = super
      suffix = SUFFIXES[exchange_operating_mic]
      return result if suffix.nil? || result.end_with?(suffix)
      "#{result}#{suffix}"
    end

    def fetch_authenticated_chart(symbol, params)
      SureYahooPrices.closed_sessions(super)
    end
  end
end

if defined?(Rails)
  Rails.application.config.to_prepare { SureYahooPrices.install }
end
