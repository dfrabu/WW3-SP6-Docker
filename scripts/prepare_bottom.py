#!/usr/bin/env python3
"""Generate WW3 bottom.dat from a realistic bathymetry NetCDF (ETOPO/GEBCO).

Output format matches ww3_grid.inp settings:
  IDLA=3 (read line-by-line top-to-bottom = north-to-south)
  IDFM=1 (free format)
  scale = 1.0

WW3 6.07.1 treats ZBIN <= ZLIM as sea and ZBIN > ZLIM as land.
With ZLIM=-0.1 in our grid, write GEBCO/ETOPO elevation (positive up):
  ocean: negative elevation (e.g. -4000), clamped to -min_depth
  land:  positive elevation/value above ZLIM (default +10)

Example:
  python3 scripts/prepare_bottom.py \
    --source /data/ETOPO_2022_v1_60s_N90W180_bed.nc \
    --var z \
    --lon-name lon --lat-name lat \
    --x0 -110 --x1 30 --y0 -80 --y1 30 --dx 0.5 --dy 0.5 \
    --out work/atlantic/bottom.dat
"""
from __future__ import annotations

import argparse
from pathlib import Path

import numpy as np
import xarray as xr


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser()
    p.add_argument("--source", required=True, help="Bathymetry NetCDF (ETOPO/GEBCO)")
    p.add_argument("--var", default=None, help="Depth/elevation variable name (auto-detect if omitted)")
    p.add_argument("--lon-name", default=None, help="Longitude coordinate name")
    p.add_argument("--lat-name", default=None, help="Latitude coordinate name")
    p.add_argument("--x0", type=float, required=True)
    p.add_argument("--x1", type=float, required=True)
    p.add_argument("--y0", type=float, required=True)
    p.add_argument("--y1", type=float, required=True)
    p.add_argument("--dx", type=float, required=True)
    p.add_argument("--dy", type=float, required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--land-depth", type=float, default=10.0, help="Value written for land/NaN (must be > ZLIM)")
    p.add_argument("--min-depth", type=float, default=10.0, help="Minimum ocean depth magnitude (written as negative elevation)")
    return p.parse_args()


def pick_name(ds, candidates):
    for c in candidates:
        if c in ds.variables or c in ds.coords:
            return c
    return None


def main() -> None:
    a = parse_args()
    ds = xr.open_dataset(a.source)
    lon_name = a.lon_name or pick_name(ds, ["lon", "longitude", "x"])
    lat_name = a.lat_name or pick_name(ds, ["lat", "latitude", "y"])
    if not lon_name or not lat_name:
        raise SystemExit(f"Could not detect lon/lat names. coords={list(ds.coords)} vars={list(ds.data_vars)}")

    var = a.var
    if not var:
        for c in ["z", "elevation", "bedrock", "topo", "depth", "Bathymetry"]:
            if c in ds.data_vars:
                var = c
                break
    if not var:
        raise SystemExit(f"Could not detect bathymetry variable. vars={list(ds.data_vars)}")

    da = ds[var]
    # Normalize lon to [-180, 180)
    lon = da[lon_name]
    if float(lon.max()) > 180:
        da = da.assign_coords({lon_name: (((lon + 180) % 360) - 180)}).sortby(lon_name)
        lon = da[lon_name]

    # Target grid centers (WW3 cell centers/points as defined by x0,y0,dx,dy)
    x = np.arange(a.x0, a.x1 + 0.5 * a.dx, a.dx)
    y = np.arange(a.y0, a.y1 + 0.5 * a.dy, a.dy)

    sub = da.sel({lon_name: slice(min(x.min(), x.max()) - 1, max(x.min(), x.max()) + 1),
                  lat_name: slice(min(y.min(), y.max()) - 1, max(y.min(), y.max()) + 1)})

    # GEBCO/ETOPO elevation: positive up, ocean negative.
    # WW3 6.07.1 in this setup marks land where ZBIN > ZLIM (ZLIM=-0.1).
    elev = sub.astype("float32").interp({lon_name: x, lat_name: y}, method="linear")

    # IDLA=3 expects top-to-bottom (north-to-south)
    elev = elev.sel({lat_name: y[::-1]})

    arr = elev.values
    land = ~np.isfinite(arr) | (arr >= 0.0)
    arr = np.where(land, abs(a.land_depth), arr)
    ocean = ~land
    arr = np.where(ocean & (arr > -abs(a.min_depth)), -abs(a.min_depth), arr)

    out = Path(a.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    with out.open("w") as f:
        for row in arr:
            f.write(" ".join(f"{v:10.3f}" for v in row) + "\n")

    print(f"Wrote {out} shape={arr.shape} (ny,nx) lon[{x[0]},{x[-1]}] lat_top={y[-1]} lat_bot={y[0]}")


if __name__ == "__main__":
    main()
