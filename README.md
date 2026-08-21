# Marea EA

Marea EA is a mean-reversion Expert Advisor for MetaTrader 5. It measures the price range of the last 80 closed bars and trades against the extremes: when a bar closes in the bottom 5% of that range it buys, when it closes in the top 5% it sells. Every trade carries a stop loss and is closed after a fixed number of bars if the move never comes. It was written and validated on EURUSD H4.

![Marea EA running on EURUSD H4](docs/screenshot.png)

## How it works

On each new bar the EA:

1. Takes the highest high and the lowest low of the last `LookbackBars` **closed** bars. That is the range.
2. Works out where the last closed bar ended inside it, on a 0 (range low) to 1 (range high) scale.
3. Buys if that value is below `Threshold`, sells if it is above `1 - Threshold`.
4. Closes anything older than `TimeoutBars` bars.

The bar that is still forming is never used, so signals do not repaint. A bar is skipped altogether if the daily rollover falls inside it, because the spread widening around rollover produces fake highs and lows.

## Requirements

- MetaTrader 5
- A **hedging** account if you leave `MaxPositions` above 1. On a netting account all entries on the same symbol are merged into a single position, so per-trade stops and the time exit stop working as intended. The EA prints a warning in the Experts log if it detects this.

## Installation

1. Copy `MareaEA.mq5` into `MQL5/Experts/` in your terminal data folder (File → Open Data Folder).
2. Refresh the Navigator or press F7 in MetaEditor to compile.
3. Drag the EA onto a EURUSD H4 chart and enable algo trading.

After the first start, check the Experts log. The EA prints the rollover hour it calculated from your broker's GMT offset; for a GMT+2/+3 broker it should be 0. If it is not, adjust `GMTOffsetWinter`.

## Inputs

### Signal
| Input | Default | What it does |
|---|---|---|
| `LookbackBars` | 80 | How many closed bars form the range |
| `Threshold` | 0.05 | How close to the edge a close must be to trigger a trade |
| `WarmupBars` | 100 | Minimum bars of history before trading starts |

### Rollover filter
| Input | Default | What it does |
|---|---|---|
| `SkipRollover` | true | Ignore the signal on the bar containing the daily rollover |
| `GMTOffsetWinter` | 2 | Your broker's GMT offset in winter |
| `ServerUsesUS_DST` | true | Whether the server clock follows US daylight saving |

### Exit
| Input | Default | What it does |
|---|---|---|
| `StopLossPips` | 250 | Stop loss distance |
| `TimeoutBars` | 36 | Close the trade after this many bars |
| `UseRangeTP` | false | Place a take profit inside the range |
| `TPRangeFraction` | 0.50 | Where in the range the TP sits (0.5 = middle) |

### Breakeven / trailing
Both are off by default. Set the trigger to 0 to keep them off.

| Input | Default | What it does |
|---|---|---|
| `BreakEvenPips` | 0 | Profit needed before the stop is moved to entry |
| `BreakEvenLockPips` | 1 | Pips locked in when that happens |
| `TrailingStartPips` | 0 | Profit needed before the trailing stop starts |
| `TrailingStopPips` | 50 | Distance kept by the trailing stop |

### Money management
| Input | Default | What it does |
|---|---|---|
| `LotMode` | Fixed lot | Fixed size or a percentage of the balance |
| `FixedLots` | 0.01 | Lot size in fixed mode |
| `BalancePercent` | 1.0 | Percentage used in percent mode (1% of 10,000 = 0.10 lots) |
| `MaxPositions` | 20 | Maximum open trades, 0 = unlimited |

### Panel and chart
`ShowPanel`, `PanelX`, `PanelY`, `PanelTextColor`, `PanelBGColor`, `ShowRangeLines`, `RangeLineColor`, `EntryZoneColor`. Display only, they do not affect trading. The panel and the lines are disabled automatically during optimization runs.

### Technical
| Input | Default | What it does |
|---|---|---|
| `MagicNumber` | 20260718 | Tags the EA's orders so it never touches other trades |
| `SlippagePoints` | 20 | Maximum accepted slippage |
| `MaxSpreadPips` | 0 | Skip entries above this spread, 0 = no limit |
| `TradeComment` | Marea EA | Comment attached to each order |

## On-chart panel

The panel shows the symbol and timeframe, server time, open positions, current spread, the size of the range, where price sits inside it as a percentage, and the profit for the day and the month (closed trades plus floating, commissions and swap included).

## A note on the defaults

The defaults sit on a wide plateau, which is why they are what they are. Squeezing a better backtest out of `LookbackBars` and `Threshold` is easy and usually meaningless: the strategy is built on the idea that price comes back from an extreme, not on one specific pair of numbers.

## Disclaimer

For educational purposes. Trading carries risk and past results say nothing about future ones. Test on a demo account before using real money.
