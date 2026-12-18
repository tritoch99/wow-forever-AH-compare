#!/usr/bin/env python3
"""Compare AHCompare scans of the faction and neutral (goblin) auction houses.

Reads AHCompare's SavedVariables (written by the in-game addon), takes the
latest scan of each auction house, and lists items that can be bought on one
side and resold on the other at a profit after the auction house cut and the
expected deposit loss.

Usage:
    python3 ahcompare.py                     # auto-find the saved file
    python3 ahcompare.py --min-listings 500  # only very high-volume items
    python3 ahcompare.py --help
"""

import argparse
import csv
import glob
import json
import os
import sys
import webbrowser
from datetime import datetime

DEFAULT_WOW = ("/home/tritoch/Faugus/battlenet/drive_c/Program Files (x86)/"
               "World of Warcraft/_forever_")


# --------------------------------------------------------------------------
# Minimal parser for WoW SavedVariables (a subset of Lua table syntax)
# --------------------------------------------------------------------------

class LuaParser:
    def __init__(self, text):
        self.s = text
        self.i = 0
        self.n = len(text)

    def skip(self):
        s, n = self.s, self.n
        while self.i < n:
            c = s[self.i]
            if c in " \t\r\n,;":
                self.i += 1
            elif s.startswith("--", self.i):
                if s.startswith("--[[", self.i):
                    end = s.find("]]", self.i)
                    self.i = n if end < 0 else end + 2
                else:
                    end = s.find("\n", self.i)
                    self.i = n if end < 0 else end + 1
            else:
                break

    def parse_assignments(self):
        result = {}
        while True:
            self.skip()
            if self.i >= self.n:
                return result
            name = self.ident()
            self.skip()
            self.expect("=")
            result[name] = self.value()

    def expect(self, ch):
        if self.s[self.i] != ch:
            raise ValueError(f"expected {ch!r} at {self.i}, got {self.s[self.i:self.i+20]!r}")
        self.i += 1

    def ident(self):
        start = self.i
        while self.i < self.n and (self.s[self.i].isalnum() or self.s[self.i] == "_"):
            self.i += 1
        if start == self.i:
            raise ValueError(f"expected identifier at {self.i}: {self.s[self.i:self.i+20]!r}")
        return self.s[start:self.i]

    def value(self):
        self.skip()
        c = self.s[self.i]
        if c == "{":
            return self.table()
        if c == '"' or c == "'":
            return self.string()
        if c == "-" or c.isdigit() or c == ".":
            return self.number()
        word = self.ident()
        if word == "true":
            return True
        if word == "false":
            return False
        if word == "nil":
            return None
        raise ValueError(f"unexpected word {word!r} at {self.i}")

    def number(self):
        start = self.i
        self.i += 1
        while self.i < self.n and self.s[self.i] in "0123456789.eExXabcdefABCDEF+-":
            # stop at "-" unless it follows an exponent marker
            if self.s[self.i] in "+-" and self.s[self.i - 1] not in "eE":
                break
            self.i += 1
        tok = self.s[start:self.i]
        try:
            return int(tok, 0)
        except ValueError:
            return float(tok)

    def string(self):
        q = self.s[self.i]
        self.i += 1
        out = []
        s = self.s
        while True:
            c = s[self.i]
            if c == q:
                self.i += 1
                return "".join(out)
            if c == "\\":
                self.i += 1
                e = s[self.i]
                if e.isdigit():
                    j = self.i
                    while j < self.i + 3 and j < self.n and s[j].isdigit():
                        j += 1
                    out.append(chr(int(s[self.i:j])))
                    self.i = j
                    continue
                out.append({"n": "\n", "t": "\t", "r": "\r"}.get(e, e))
                self.i += 1
            else:
                out.append(c)
                self.i += 1

    def table(self):
        self.expect("{")
        result = {}
        arr_index = 1
        while True:
            self.skip()
            c = self.s[self.i]
            if c == "}":
                self.i += 1
                break
            if c == "[":
                self.i += 1
                key = self.value()
                self.skip()
                self.expect("]")
                self.skip()
                self.expect("=")
                v = self.value()
                if v is not None:
                    result[key] = v
            else:
                save = self.i
                if c.isalpha() or c == "_":
                    name = self.ident()
                    self.skip()
                    if self.i < self.n and self.s[self.i] == "=":
                        self.i += 1
                        result[name] = self.value()
                        continue
                    self.i = save
                # WoW writes array-style entries with `nil` for holes
                # (e.g. low copper prices); skip those but keep the index.
                v = self.value()
                if v is not None:
                    result[arr_index] = v
                arr_index += 1
        return result


def load_lua_file(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return LuaParser(f.read()).parse_assignments()


def as_list(tbl):
    """Lua array table (dict with 1..n keys) -> Python list."""
    if isinstance(tbl, list):
        return tbl
    return [tbl[k] for k in sorted(k for k in tbl if isinstance(k, int))]


# --------------------------------------------------------------------------
# Price helpers
# --------------------------------------------------------------------------

def fmt_money(copper):
    copper = int(round(copper))
    sign = "-" if copper < 0 else ""
    copper = abs(copper)
    g, rem = divmod(copper, 10000)
    s, c = divmod(rem, 100)
    if g:
        return f"{sign}{g}g{s:02d}s{c:02d}c"
    if s:
        return f"{sign}{s}s{c:02d}c"
    return f"{sign}{c}c"


class ItemSide:
    """One item on one auction house: a price ladder of (unit price, qty)."""

    def __init__(self, raw, kind="full"):
        self.qty = int(raw.get("q", 0))
        self.summary = kind == "summary"
        if self.summary:
            # Auctionator summary scan: only the lowest price and total quantity.
            self.listings = None
            self.ladder = [(int(raw["m"]), self.qty)] if raw.get("m") else []
        else:
            self.listings = int(raw.get("n", 0))
            self.ladder = sorted((int(p), int(q)) for p, q in raw.get("p", {}).items())
        self.buyout_qty = sum(q for _, q in self.ladder)

    def min(self):
        return self.ladder[0][0] if self.ladder else None

    def quantile(self, frac):
        """Unit price at which `frac` of the buyout quantity is cheaper."""
        if not self.ladder:
            return None
        target = max(1, frac * self.buyout_qty)
        seen = 0
        for price, q in self.ladder:
            seen += q
            if seen >= target:
                return price
        return self.ladder[-1][0]


# --------------------------------------------------------------------------
# Analysis
# --------------------------------------------------------------------------

def find_saved_file(wow_dir):
    hits = glob.glob(os.path.join(wow_dir, "WTF", "Account", "*", "SavedVariables", "AHCompare.lua"))
    return hits[0] if hits else None


def load_vendor_prices(wow_dir, db):
    vendor = {int(k): int(v) for k, v in db.get("vendor", {}).items()}
    # Fall back to Auctionator's vendor cache for anything missing.
    for path in glob.glob(os.path.join(wow_dir, "WTF", "Account", "*", "SavedVariables", "Auctionator.lua")):
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                text = f.read()
            start = text.find("AUCTIONATOR_VENDOR_PRICE_CACHE = {")
            if start < 0:
                continue
            p = LuaParser(text)
            p.i = text.find("{", start)
            cache = p.table()
            for k, v in cache.items():
                try:
                    vendor.setdefault(int(k), int(v))
                except (TypeError, ValueError):
                    pass
        except (OSError, ValueError, IndexError):
            pass
    return vendor


def latest_scans(db):
    latest = {}
    for scan in as_list(db.get("scans", {})):
        ah = scan.get("ah")
        if ah and (ah not in latest or scan.get("time", 0) > latest[ah].get("time", 0)):
            latest[ah] = scan
    return latest


def evaluate(src, dst, cut_dst, deposit_rate_dst, sell_through, vendor_price,
             undercut, sell_quantile, min_margin, max_share, mail_unit=0):
    """Buy cheap units on `src`, relist them on `dst`.

    Returns None if there is no profitable volume, else a dict of figures.
    """
    if dst.summary or src.summary:
        return evaluate_summary(src, dst, cut_dst, deposit_rate_dst, sell_through,
                                vendor_price, undercut, min_margin, max_share, mail_unit)
    floor = dst.quantile(sell_quantile)
    if floor is None or src.min() is None:
        return None
    sell_price = max(1, floor - undercut)
    deposit_loss = (vendor_price or 0) * deposit_rate_dst * (1 - sell_through)
    net_per_unit = sell_price * (1 - cut_dst) - deposit_loss - mail_unit
    max_buy_price = net_per_unit / (1 + min_margin)

    # Don't plan to flood the destination: cap at a share of its supply
    # (with at least one stack's worth when the destination is thin).
    cap = max(int(dst.buyout_qty * max_share), 1)

    units, cost = 0, 0
    for price, q in src.ladder:
        if price > max_buy_price or units >= cap:
            break
        take = min(q, cap - units)
        units += take
        cost += take * price
    if units == 0:
        return None

    profit = units * net_per_unit - cost
    return {
        "sell_price": sell_price,
        "net_per_unit": net_per_unit,
        "buy_max": max_buy_price,
        "units": units,
        "cost": cost,
        "avg_buy": cost / units,
        "profit": profit,
        "roi": profit / cost if cost else 0,
    }


def evaluate_summary(src, dst, cut_dst, deposit_rate_dst, sell_through,
                     vendor_price, undercut, min_margin, max_share, mail_unit=0):
    """Same idea with only lowest prices known: per-unit margin at the floor.

    Units are an upper bound: we don't know how many source units sit at the
    lowest price, so `units` is the most the destination could absorb.
    """
    if src.min() is None or dst.min() is None:
        return None
    sell_price = max(1, dst.min() - undercut)
    deposit_loss = (vendor_price or 0) * deposit_rate_dst * (1 - sell_through)
    net_per_unit = sell_price * (1 - cut_dst) - deposit_loss - mail_unit
    max_buy_price = net_per_unit / (1 + min_margin)
    buy = src.min()
    if buy > max_buy_price:
        return None
    units = max(min(src.qty, int(dst.qty * max_share)), 1)
    per_unit = net_per_unit - buy
    return {
        "sell_price": sell_price,
        "net_per_unit": net_per_unit,
        "buy_max": max_buy_price,
        "units": units,
        "cost": units * buy,
        "avg_buy": buy,
        "profit": units * per_unit,
        "per_unit": per_unit,
        "roi": per_unit / buy,
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--wow-dir", default=DEFAULT_WOW, help="WoW _forever_ folder")
    ap.add_argument("--file", help="path to AHCompare.lua SavedVariables (default: auto-find)")
    ap.add_argument("--min-listings", type=int, default=100,
                    help="minimum number of auctions for the item on BOTH auction houses (default 100)")
    ap.add_argument("--min-qty", type=int, default=1000,
                    help="for summary scans (no listing counts): minimum total quantity on BOTH sides (default 1000)")
    ap.add_argument("--cut-faction", type=float, default=0.05, help="faction AH cut of the sale (default 0.05)")
    ap.add_argument("--cut-neutral", type=float, default=0.15, help="neutral AH cut of the sale (default 0.15)")
    ap.add_argument("--deposit-faction", type=float, default=0.15,
                    help="faction deposit as a fraction of vendor price per unit for your usual duration (default 0.15)")
    ap.add_argument("--deposit-neutral", type=float, default=0.75,
                    help="neutral deposit as a fraction of vendor price per unit (default 0.75, ~5x faction)")
    ap.add_argument("--sell-through", type=float, default=0.7,
                    help="share of listings you expect to sell (deposit is lost on the rest, default 0.7)")
    ap.add_argument("--sell-quantile", type=float, default=0.05,
                    help="destination price you expect to sell at, as a quantity quantile (default 0.05 = near the floor)")
    ap.add_argument("--undercut", type=int, default=1, help="copper to undercut the destination price by (default 1)")
    ap.add_argument("--min-margin", type=float, default=0.10,
                    help="only buy units that leave at least this return after costs (default 0.10 = 10%%)")
    ap.add_argument("--mail-cost", type=float, default=30,
                    help="postage per mail slot in copper, one stack per slot (default 30)")
    ap.add_argument("--no-mail", action="store_true", help="don't count postage (you carry the items yourself)")
    ap.add_argument("--max-share", type=float, default=0.25,
                    help="buy at most this share of the destination's quantity (default 0.25)")
    ap.add_argument("--top", type=int, default=25, help="rows to show per direction (default 25)")
    ap.add_argument("--csv", default="ahcompare_report.csv", help="CSV output path (default ahcompare_report.csv)")
    ap.add_argument("--html", default="ahcompare_report.html",
                    help="interactive report output path (default ahcompare_report.html)")
    ap.add_argument("--no-open", action="store_true", help="don't open the HTML report in a browser")
    args = ap.parse_args()

    path = args.file or find_saved_file(args.wow_dir)
    if not path or not os.path.exists(path):
        sys.exit("AHCompare.lua not found. Scan both auction houses in game, then /reload or log out.")

    db = load_lua_file(path).get("AHCOMPARE_DB", {})
    names = {int(k): v for k, v in db.get("names", {}).items()}
    vendor = load_vendor_prices(args.wow_dir, db)
    stacks = {int(k): int(v) for k, v in db.get("stack", {}).items()}
    scans = latest_scans(db)

    faction_names = [ah for ah in scans if ah != "Neutral"]
    missing = []
    if not faction_names:
        missing.append("  - faction (Horde/Alliance): scan a city auction house, e.g. Orgrimmar")
    if "Neutral" not in scans:
        missing.append("  - Neutral: scan the goblin auction house in Booty Bay or Ratchet")
    if missing:
        have = ", ".join(sorted(scans)) or "none"
        sys.exit(f"Missing scan data (scans found: {have}):\n" + "\n".join(missing) +
                 "\nThen /reload or log out so the game writes the scans to disk.")
    faction = max(faction_names, key=lambda ah: scans[ah].get("time", 0))

    fscan, nscan = scans[faction], scans["Neutral"]
    for label, s in ((faction, fscan), ("Neutral", nscan)):
        when = datetime.fromtimestamp(s.get("time", 0)).strftime("%Y-%m-%d %H:%M")
        n_items = len(s.get("items", {}))
        n_auctions = s.get("auctions") or sum(int(v.get("n", 0)) for v in s.get("items", {}).values())
        size = f"{n_auctions:>6} auctions, {n_items:>5} items" if n_auctions else f"{n_items:>6} items"
        print(f"{label:>8} {s.get('kind', 'full')} scan: {when}  {size}  ({s.get('zone', '?')})")
    gap_h = abs(fscan.get("time", 0) - nscan.get("time", 0)) / 3600
    if gap_h > 6:
        print(f"  note: the two scans are {gap_h:.1f} hours apart; prices may have moved.")

    fkind, nkind = fscan.get("kind", "full"), nscan.get("kind", "full")
    fitems = {int(k): ItemSide(v, fkind) for k, v in fscan.get("items", {}).items()}
    nitems = {int(k): ItemSide(v, nkind) for k, v in nscan.get("items", {}).items()}
    summary_mode = "summary" in (fkind, nkind)
    if summary_mode:
        print("  note: using Auctionator summary scan data (lowest price + total quantity only).")
        print("        'units' and 'profit' are an upper bound; a /ahc scan gives the full price ladder.")

    rows = []
    to_neutral, to_faction = [], []
    for item_id in sorted(set(fitems) & set(nitems)):
        f, n = fitems[item_id], nitems[item_id]
        name = names.get(item_id, f"item {item_id}")
        vp = vendor.get(item_id)
        row = {
            "item_id": item_id, "name": name, "vendor": vp,
            f"{faction}_listings": f.listings, f"{faction}_qty": f.qty,
            f"{faction}_min": f.min(), f"{faction}_p25": f.quantile(0.25), f"{faction}_median": f.quantile(0.5),
            "Neutral_listings": n.listings, "Neutral_qty": n.qty,
            "Neutral_min": n.min(), "Neutral_p25": n.quantile(0.25), "Neutral_median": n.quantile(0.5),
        }
        if summary_mode:
            high_volume = f.qty >= args.min_qty and n.qty >= args.min_qty
        else:
            high_volume = f.listings >= args.min_listings and n.listings >= args.min_listings

        # Postage per unit, assuming full stacks; unknown stack size counts as 1.
        mail_unit = 0 if args.no_mail else args.mail_cost / stacks.get(item_id, 1)
        common = dict(sell_through=args.sell_through, vendor_price=vp, undercut=args.undercut,
                      sell_quantile=args.sell_quantile, min_margin=args.min_margin, max_share=args.max_share,
                      mail_unit=mail_unit)
        fn = evaluate(f, n, args.cut_neutral, args.deposit_neutral, **common)
        nf = evaluate(n, f, args.cut_faction, args.deposit_faction, **common)
        row["to_neutral_units"] = fn["units"] if fn else 0
        row["to_neutral_profit"] = round(fn["profit"]) if fn else 0
        row["to_faction_units"] = nf["units"] if nf else 0
        row["to_faction_profit"] = round(nf["profit"]) if nf else 0
        row["high_volume"] = high_volume
        rows.append(row)

        if high_volume:
            if fn:
                to_neutral.append((name, item_id, f, n, fn, vp))
            if nf:
                to_faction.append((name, item_id, n, f, nf, vp))

    def show(title, src_label, dst_label, entries):
        crit = f"{args.min_qty} units" if summary_mode else f"{args.min_listings} listings"
        print(f"\n=== {title} (both sides >= {crit}) ===")
        if not entries:
            print("  nothing profitable at these settings.")
            return
        entries.sort(key=lambda e: e[4]["profit"], reverse=True)
        vol = "qty" if summary_mode else "list"
        hdr = (f"{'Item':<30} {src_label[:3]+' '+vol:>8} {dst_label[:3]+' '+vol:>8} "
               f"{'buy avg':>11} {'buy up to':>11} {'sell at':>11} {'units':>6} {'profit':>12} {'ROI':>6}")
        print(hdr)
        print("-" * len(hdr))
        for name, _, src, dst, r, _ in entries[:args.top]:
            sv, dv = (src.qty, dst.qty) if summary_mode else (src.listings, dst.listings)
            print(f"{name[:30]:<30} {sv:>8} {dv:>8} "
                  f"{fmt_money(r['avg_buy']):>11} {fmt_money(r['buy_max']):>11} {fmt_money(r['sell_price']):>11} "
                  f"{r['units']:>6} {fmt_money(r['profit']):>12} {r['roi']*100:>5.0f}%")

    show(f"Buy on {faction}, sell on Neutral (15% cut)", faction, "Neutral", to_neutral)
    show(f"Buy on Neutral, sell on {faction} (5% cut)", "Neutral", faction, to_faction)

    missing_vendor = sum(1 for e in to_neutral + to_faction if e[5] is None)
    if missing_vendor:
        print(f"\n  note: {missing_vendor} listed item(s) have no known vendor price; their deposit was treated as 0.")

    if rows:
        with open(args.csv, "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
            w.writeheader()
            w.writerows(rows)
        print(f"\nAll {len(rows)} items seen on both auction houses written to {os.path.abspath(args.csv)}")
    print("Prices in the CSV are in copper per unit.")

    write_html(args, faction, fscan, nscan, fitems, nitems, names, vendor, stacks)


def ladder_for_export(side):
    """Price ladder trimmed to the cheaper part, which is all the report uses."""
    out, seen = [], 0
    limit = side.buyout_qty * 0.6
    for price, q in side.ladder:
        out.append([price, q])
        seen += q
        if (seen >= limit and len(out) >= 20) or len(out) >= 400:
            break
    return out


def write_html(args, faction, fscan, nscan, fitems, nitems, names, vendor, stacks):
    template_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "report_template.html")
    try:
        with open(template_path, encoding="utf-8") as f:
            template = f.read()
    except OSError:
        print(f"report_template.html not found next to the script; skipping the HTML report.")
        return

    def side(s):
        return {"n": s.listings, "q": s.qty, "bq": s.buyout_qty, "s": s.summary,
                "med": s.quantile(0.5), "l": ladder_for_export(s)}

    items = []
    for item_id in sorted(set(fitems) & set(nitems)):
        f, n = fitems[item_id], nitems[item_id]
        if not f.ladder or not n.ladder:
            continue
        items.append({"id": item_id, "name": names.get(item_id, f"item {item_id}"),
                      "v": vendor.get(item_id), "st": stacks.get(item_id), "f": side(f), "n": side(n)})

    def scan_info(s):
        return {"time": s.get("time", 0), "zone": s.get("zone", "?"), "kind": s.get("kind", "full")}

    payload = {
        "faction": faction,
        "scans": {"faction": scan_info(fscan), "neutral": scan_info(nscan)},
        "defaults": {
            "minListings": args.min_listings, "minQty": args.min_qty,
            "cutFaction": args.cut_faction, "cutNeutral": args.cut_neutral,
            "depFaction": args.deposit_faction, "depNeutral": args.deposit_neutral,
            "sellThrough": args.sell_through, "sellQuantile": args.sell_quantile,
            "undercut": args.undercut, "minMargin": args.min_margin, "maxShare": args.max_share,
            "includeMail": not args.no_mail, "mailCost": args.mail_cost,
        },
        "items": items,
    }
    data = json.dumps(payload, separators=(",", ":")).replace("</", "<\\/")
    html = template.replace("/*__DATA__*/null", data)
    with open(args.html, "w", encoding="utf-8") as f:
        f.write(html)
    out = os.path.abspath(args.html)
    print(f"Interactive report: {out}")
    if not args.no_open:
        webbrowser.open("file://" + out)


if __name__ == "__main__":
    main()
