# WoW Forever AH Compare

Find items worth moving between your faction auction house (Horde/Alliance)
and the neutral goblin auction house (Booty Bay, Ratchet, Gadgetzan, Everlook)
in WoW Forever, after the auction house cut and deposit.

Auctionator keeps one price database per faction, so scans of the faction and
neutral auction houses get mixed together. This project records them separately.

## Parts

- **`AHCompare/`**: the in-game addon. It saves full auction house scans
  separately for each auction house, and shows the comparison in game: a
  minimap button with a scan/report menu, and a report window with a
  shopping list for your budget. It also captures Auctionator's summary
  scans, which only include the lowest price and total quantity.
- **`ahcompare.py`** and **`report_template.html`** (optional): the same
  comparison outside the game. The Python script has no dependencies, prints
  the results, writes a CSV, and opens an interactive web report.

## Install

Copy the `AHCompare` folder into `World of Warcraft/_forever_/Interface/AddOns/`
and restart the game.

## Use in game

1. At your faction auction house, click the coin button on the minimap and
   choose **Scan**. The menu shows which auction house was detected, counts
   down the server's 15-minute cooldown, and tells you when data is slow or
   the request seems to have been ignored. If the auction house is detected
   wrong, type `/ahc set neutral` (or `horde` / `alliance`) first.
2. Do the same at a goblin auction house (Booty Bay, Ratchet).
3. Choose **Generate report** in the menu. It warns you if the data is old
   or the two scans are far apart.

![Minimap menu showing the detected auction house, scan button and data age](docs/screenshots/minimap-menu.png)

The report window has three tabs:

- **Shopping list:** enter the gold you have. The list spends it on the best
  return per gold first, counting deposits (paid when you post, refunded on
  sale) as gold you need up front. It keeps the list to a few items, each
  worth at least a minimum profit.
- **All opportunities:** click a column header to sort, scroll with the
  mouse wheel, and hover a row for details. The x button hides an item.
- **Settings:** names to exclude (comma separated, `Waylaid Crate, Writ` by
  default), fees and assumptions, postage, and hidden items.

**Shopping list**

![Shopping list tab: budget inputs, totals, and the items to buy](docs/screenshots/shopping-list.png)

**All opportunities**

![All opportunities tab: sortable table of every profitable item](docs/screenshots/all-opportunities.png)

**Settings**

![Settings tab: exclusions, fees and assumptions, hidden items](docs/screenshots/settings.png)

Items marked with a warning icon have suspicious price spreads, such as a
cheapest listing far below the typical price. Hover for the reason. They're
left out of the shopping list by default. Calculations run over several
frames with a progress bar, so the game doesn't stutter.

Commands: `/ahc report`, `/ahc scan [force]`, `/ahc set neutral|horde|alliance`,
`/ahc status`, `/ahc minimap` (hide/show the button), `/ahc clear`.

## Use outside the game (optional)

Type `/reload` or log out so the game writes the scans to disk, then run:

```bash
python3 ahcompare.py --wow-dir "/path/to/World of Warcraft/_forever_"
```

Pass `--no-open` to write the web report without opening a browser.
Settings in the web report are saved in your browser between runs.

## How the numbers work

The addon and the script use the same math. For each direction they list
items with enough listings on both sides (default 100). For each item they show:

- the average buy price and the most worth paying per unit
- the expected sell price, just under the cheapest 5% of what's listed on the other side
- how many units to move and the profit after costs

It also writes every item seen on both auction houses to `ahcompare_report.csv`.

Settings you can change (in the addon's Settings tab, or see `--help` for the script):

| Option | Default | Meaning |
|---|---|---|
| `--cut-faction` / `--cut-neutral` | 0.05 / 0.15 | Auction house cut of the sale |
| `--deposit-faction` / `--deposit-neutral` | 0.15 / 0.75 | Deposit as a fraction of vendor price. Calibrate from the in-game deposit. |
| `--sell-through` | 0.7 | Share of listings expected to sell (the deposit is lost on the rest) |
| `--min-margin` | 0.10 | Minimum return on each unit bought |
| `--max-share` | 0.25 | Most of the other side's supply to plan on moving |
| `--mail-cost` / `--no-mail` | 30 | Postage per mail slot in copper, or leave postage out (addon: "Include postage" checkbox) |

Postage is counted per unit as the cost per mail slot divided by the item's
stack size, assuming full stacks, since each slot holds one stack. It's
included in profit and in the gold you need up front. It matters most for
cheap items that stack small. The addon records stack sizes when it scans.
Until it knows an item's stack size, it assumes one item per slot (the most
expensive case) and marks the item with a warning.

Things to check yourself before buying:

- Items with variants are grouped by item ID. Random-suffix gear and
  containers like "Waylaid Crate" can show misleading spreads, so check them
  in game first.
- WoW Forever's deposit formula hasn't been published, so the deposit
  defaults are estimates.
