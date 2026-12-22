# Sure extensions

Three optional extensions for self-hosted [Sure](https://github.com/we-promise/sure):

- [Home](#home) (`activity`): compare income and expenses, then see how much of the surplus went into investments.
- [Amortisation](#spread-a-payment) (`spread`): spread payments and reimbursements across reporting periods without changing the ledger.
- [Portfolio](#portfolio-returns) (`xirr`): compare returns in the holding’s currency and your reporting currency.

It also includes an optional [Yahoo Finance fix](#yahoo-finance-prices) for ASX and rate-limited price updates.

Tested with [Sure 2026.12.9](https://github.com/we-promise/sure/commit/11516da1e529cd6d335cc74040d152585cdf84a2) only. These unofficial Rails overrides need no custom image or database migration. Screenshots use fictional data.

## Home

Income & Expenses replaces Outflows. Both tabs follow the Home date picker. Select a category to see its transactions.

![Income and expenses with a 50.5% savings rate and a spending breakdown](docs/images/activity.png)

Turn off **Count investing as spending** in Sure’s budget preferences to separate savings from investment funding. Here, investing $1,900 of a $2,840 surplus leaves $940.

![Cashflow and investment funding shown separately](docs/images/cashflow.png)

- Investing more than the surplus draws on existing cash. Only spending more than income creates a deficit.
- Confirmed transfers from investment or crypto accounts to deposit accounts offset contributions. Selling a holding and leaving the proceeds at the broker does not.

## Spread a payment

![Cash and Amortised switch](docs/images/switch.png)

Cash uses payment dates. Amortised, the default, allocates payments over time. The browser remembers your choice across Home, Reports and Plan. A calendar icon marks affected sections.

Add one instruction to the notes of a transaction or split. Unmarked payments keep their original dates.

| Example | Coverage |
| --- | --- |
| `@spread(28)` | 28 days starting on the payment date |
| `@spread(1m)` or `@spread(1y)` | One calendar month or year from payment |
| `@spread(2026-04-01,2026-06-30)` | Both dates inclusive |
| `@spread(forward:pay,14)` | Payday through the day before the next payday. Fallback: 14 days. |
| `@spread(backward:water,3m)` | Day after the previous bill through this bill. Fallback: three months. |

Reuse the same key for recurring payments. If the adjacent payment is missing or too far away, the extension tries the specified duration, then the median interval, then the payment date.

### Link a reimbursement

Use the same category for both entries. Give each original payment a unique ID.

| Entry | Notes |
| --- | --- |
| Original payment | `@spread(30) @spread-id(item-001)` |
| Each reimbursement | `@spread(ref:item-001)` |

Reimbursements offset the same 30 days, regardless of when they arrive. Missing or duplicate IDs leave reimbursements on their payment dates.

Amortised reports count only the portion accrued through today. Budget rollover is calculated separately in memory. Biggest Expenses, transaction lists, exports, balances, goals and portfolio returns stay unchanged.

## Portfolio returns

[XIRR](https://en.wikipedia.org/wiki/Internal_rate_of_return#Exact_dates_of_cash_flows) is the annualised, money-weighted return since inception, regardless of the selected period.

![Holdings with local and USD XIRR columns](docs/images/holdings.png)

- **Holdings:** returns include trades, linked income and fees. Incomplete history can distort results. A dash means the return is unavailable.
- **Super accounts:** returns use contributions net of contribution tax. Check imported descriptions: the fallback looks for English phrases such as `employer contribution`.

![Super account card showing a 10% annualised return](docs/images/accounts.png)

Excluding an entry from everyday reports does not remove it from XIRR.

## Install with Docker Compose

The initializer runs with Sure’s permissions. Review the code, test on a disposable instance and back up your database and Compose file before deployment.

Clone beside your Compose file. Replace `COMMIT` with the revision you reviewed:

```sh
git clone https://github.com/knthmn/sure-extensions.git
git -C sure-extensions switch --detach COMMIT
```

Append both mounts to the web service’s existing volumes. Replace `web` with your service name. Leave the worker unchanged.

```yaml
services:
  web:
    volumes:
      - ./sure-extensions:/opt/sure-extensions:ro
      - ./sure-extensions/init.rb:/rails/config/initializers/sure_extensions.rb:ro
```

All features load by default. To enable only some, list them in the web service environment, for example `SURE_EXTENSIONS: "spread,xirr"`.

```sh
docker compose config -q
docker compose up -d --no-deps --force-recreate web
```

- **Verify:** check the switch and charts on Home. Enable Sure’s preview features for Plan and Portfolio.
- **Update:** test each Sure upgrade against the extensions. Recreate the web service after changing code or settings.
- **Uninstall:** remove both mounts and any extension settings, then recreate the web service. Annotations remain as plain text.

### Yahoo Finance prices

`lib/yahoo_prices.rb` is a separate fix for Sure 2026.12.9. It avoids rate limiting caused by Sure’s browser user agent, adds the `.AX` suffix for ASX securities and ignores prices from sessions that have not closed.

Mount it into both the web and worker services, then select Yahoo Finance as the price provider for each security:

```yaml
- ./sure-extensions/lib/yahoo_prices.rb:/rails/config/initializers/sure_yahoo_prices.rb:ro
```

## Development

Run in the checkout with Ruby 3.4 and Bundler:

```sh
bundle install
bundle exec ruby test/extensions_test.rb
bundle exec stree check init.rb lib/*.rb test/*.rb
```

Replace `check` with `write` to format Ruby files in place.

Run integration tests **only on a disposable Sure instance** with calendar months and no existing budgets. Substitute the test database name and login:

```sh
docker compose exec -T -e SURE_EXTENSIONS_TEST_DB=demo \
  -e SURE_EXTENSIONS_TEST_USER=user@example.com web \
  bundle exec rails runner /opt/sure-extensions/test/integration.rb
```

Tested image: `ghcr.io/we-promise/sure@sha256:e0b7770bfcbeb6ea02a9508bd53b12ee20822c1c43111c7e73a204210ab99d67`.

## License

[GNU AGPL v3](LICENSE). Includes adaptations of [Sure](https://github.com/we-promise/sure).
