# WoW Forever AH Compare

Find items worth moving between your faction auction house (Horde/Alliance)
and the neutral goblin auction house (Booty Bay, Ratchet, Gadgetzan, Everlook)
in WoW Forever, after the auction house cut and deposit.

Auctionator keeps one price database per faction, so scans of the faction and
neutral auction houses get mixed together. This project records them separately.

## Parts

- **`AHCompare/`**: an in-game addon. It saves full auction house scans separately
  for each auction house, with the listing count, quantity and price ladder
  for every item. It also captures Auctionator's summary scans, which only
  include the lowest price and total quantity.
- **`ahcompare.py`**: a Python 3 script with no dependencies. It reads the
  addon's saved data, prints profitable items in both directions, and writes
  an interactive report (`ahcompare_report.html`) that opens in your browser.
- **`report_template.html`**: the page the report is built from. Keep it next
  to the script.

## Install

Copy the `AHCompare` folder into `World of Warcraft/_forever_/Interface/AddOns/`
and restart the game.

## Use

1. At your faction auction house, type `/ahc scan`. The server allows one full
   scan every 15 minutes. The addon reports progress, warns you if you're
   still on cooldown, and tells you when the request seems to have been ignored.
2. At a goblin auction house, do the same. If it's detected wrong, type
   `/ahc set neutral` (or `horde` / `alliance`) before scanning.
3. Type `/reload` or log out so the game writes the scans to disk.
4. Run the script:

   ```bash
   python3 ahcompare.py --wow-dir "/path/to/World of Warcraft/_forever_"
   ```

Other commands: `/ahc status`, `/ahc clear`, `/ahc scan force`.

Pass `--no-open` to write the report without opening a browser.

## Interactive report

- **Shopping list:** enter the gold you have. The planner spends it on the
  best return per gold first, counting deposits (paid when you post,
  refunded on sale) as gold you need up front. It keeps the list to a few
  items, each worth at least a minimum profit.
- **All opportunities:** click any column to sort. ✕ hides an item and ↺
  brings it back.
- **Exclude names containing:** one pattern per line. Defaults to
  `Waylaid Crate` and `Writ`.
- **⚠ marks** items with suspicious price spreads, such as a cheapest listing
  far below the typical price. Hover over the mark for the reason. ⚠ items
  are left out of the shopping list by default.
- **Fees and assumptions:** cuts, deposits, sell-through and margins can be
  changed live.

Settings are saved in your browser between runs.

## What the report shows

For each direction, the script lists items with enough listings on both
sides (`--min-listings`, default 100). For each item it shows:

- the average buy price and the most worth paying per unit
- the expected sell price, just under the cheapest 5% of what's listed on the other side
- how many units to move and the profit after costs

It also writes every item seen on both auction houses to `ahcompare_report.csv`.

Settings you can change (see `--help`):

| Option | Default | Meaning |
|---|---|---|
| `--cut-faction` / `--cut-neutral` | 0.05 / 0.15 | Auction house cut of the sale |
| `--deposit-faction` / `--deposit-neutral` | 0.15 / 0.75 | Deposit as a fraction of vendor price. Calibrate from the in-game deposit. |
| `--sell-through` | 0.7 | Share of listings expected to sell (the deposit is lost on the rest) |
| `--min-margin` | 0.10 | Minimum return on each unit bought |
| `--max-share` | 0.25 | Most of the other side's supply to plan on moving |

Things to check yourself before buying:

- Items with variants are grouped by item ID. Random-suffix gear and
  containers like "Waylaid Crate" can show misleading spreads, so check them
  in game first.
- WoW Forever's deposit formula hasn't been published, so the deposit
  defaults are estimates.
