require "minitest/autorun"
require "bigdecimal/util"
require "date"
require_relative "../lib/periods"
require_relative "../lib/report"
require_relative "../lib/flows"
require_relative "../lib/yahoo_prices"

class IncomeStatement
  module Sankey
    INVESTED_COLOR = "blue"
  end
end

module Money
  Currency = Data.define(:symbol)
end

class ExtensionsTest < Minitest::Test
  DAY = Date.new(2024, 1, 31)

  def periods(*rows)
    SureSpread::Periods.new(
      rows.each_with_index.map { |(delta, note), i| [i, DAY + delta, note] }
    )
  end

  def test_calendar_and_fixed_periods
    data =
      periods(
        [0, "@spread(1m)"],
        [29, "@spread(1y)"],
        [0, "@spread(30)"],
        [0, "@spread(2023-12-31,2024-01-01)"]
      )
    assert_equal [29, 365, 30, 2], data.ranges.values.map(&:count)
  end

  def test_repayments_are_not_boundaries
    data =
      periods(
        [0, "@spread(forward:lease,1m) @spread-id(first)"],
        [4, "@spread(ref:first)"],
        [27, "@spread(forward:lease,1m)"]
      )
    assert_equal DAY..(DAY + 26), data.ranges[0]
    assert_equal data.ranges[0], data.ranges[1]
    assert_equal [2], data.estimated
  end

  def test_duplicate_dates_and_backwards
    data =
      periods(
        [0, "@spread(backward:water,30)"],
        [35, "@spread(backward:water)"],
        [35, "@spread(backward:water)"]
      )
    assert_equal (DAY + 1)..(DAY + 35), data.ranges[1]
    assert_equal data.ranges[1], data.ranges[2]
  end

  def test_missing_and_invalid
    data =
      periods(
        [0, "@spread(ref:absent)"],
        [1, "@spread(0)"],
        [2, "@spread(2023-02-29,2023-04-01)"],
        [3, "@spread(forward:unknown)"],
        [4, "@spread(9999)"]
      )
    assert_equal (0..4).to_a, data.issues.sort
  end

  def test_signed_cent_conservation
    data = periods([0, "@spread(365)"])
    %w[-10.01 0.02 721.73].each do |amount|
      assert_equal amount.to_d,
                   data.ranges[0].sum { |d| data.portion(0, amount.to_d, d..d) }
    end
  end

  def test_fx_uses_last_known_rate_or_first_available
    report = SureXirr::Report.new([], DAY, "USD")
    rates = [[DAY, 1], [DAY + 3, 2]]
    assert_nil report.send(:rate_on, [], DAY)
    assert_equal 1, report.send(:rate_on, rates, DAY - 1)
    assert_equal 1, report.send(:rate_on, rates, DAY + 2)
    assert_equal 2, report.send(:rate_on, rates, DAY + 3)
  end

  def chart(type = "ETF")
    {
      "chart" => {
        "result" => [
          {
            "meta" => {
              "instrumentType" => type,
              "currentTradingPeriod" => {
                "regular" => {
                  "start" => 1_000,
                  "end" => 2_000
                }
              }
            },
            "timestamp" => [500, 1_000, 1_500],
            "indicators" => {
              "quote" => [{ "close" => [1.0, nil, 2.0] }]
            }
          }
        ]
      }
    }
  end

  def closes(data, now)
    SureYahooPrices.closed_sessions(data, now: Time.at(now)).dig(
      "chart",
      "result",
      0,
      "indicators",
      "quote",
      0,
      "close"
    )
  end

  def test_open_session_is_not_a_close
    assert_equal [1.0, nil, nil], closes(chart, 1_600)
    assert_equal [1.0, nil, nil], closes(chart, 2_100)
    assert_equal [1.0, nil, 2.0], closes(chart, 3_800)
    assert_equal [1.0, nil, 2.0], closes(chart("CURRENCY"), 1_600)
    empty = { "chart" => { "result" => nil } }
    assert_equal empty, SureYahooPrices.closed_sessions(empty)
  end

  def test_net_funding
    [-300, 0, 300].product([-500, -300, -100, 0, 100, 300, 500])
      .each do |surplus, net|
        graph =
          SureDashboard::Funding.new(surplus.to_d, net.to_d, "USD", false).graph
        graph[:nodes].each_with_index do |node, index|
          sign = {
            "operating" => surplus,
            "investing" => -net,
            "balance" => net - surplus
          }.fetch(node[:id])
          side = sign.positive? ? :source : :target
          assert_equal sign.abs,
                       graph[:links]
                         .select { |link| link[side] == index }
                         .sum { |link| link[:value] }
        end
      end
  end
end
