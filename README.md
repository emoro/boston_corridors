# Boston Metro Economic Corridors

Economic corridor polygons from Foursquare POIs: HDBSCAN clustering (no streets), residential POIs excluded, then polygonize each cluster.

## How to run

### 1. Install R dependencies

In R:

```r
install.packages(c("sf", "dplyr", "readr", "osmdata", "units", "reticulate", "concaveman"))
```

Install Python `hdbscan` for R’s reticulate:

```r
reticulate::py_install("hdbscan")
```

(Or in a terminal: `pip install hdbscan` and ensure R’s reticulate uses that Python.)

### 2. Execute the script

From the **project root** (`economic_corridors`):

**Terminal:**

```bash
cd /Users/emoro/Programas/economic_corridors
Rscript R/get_economic_corridors.R
```

**R or RStudio:**

```r
setwd("/Users/emoro/Programas/economic_corridors")
source("R/get_economic_corridors.R")
```

### 3. Output

- **GeoPackage:** `data/boston_metro_economic_corridors.gpkg` (corridor polygons with `cluster` and `poi_total`).

Uncomment the last `mapview::mapview(areas)` line in the script to open an interactive map after running (requires `install.packages("mapview")`).

## Data

- **POIs:** `data/14460_foursquare_verified.csv` (pipe-delimited). Residential POIs are dropped so clusters reflect economic activity only.

## Parameters

Edit the “Parameters” block at the top of `R/get_economic_corridors.R` to tune:

- `min_cluster_size`, `min_samples` — HDBSCAN
- `min_cluster_pois` — drop clusters with fewer POIs
- `inner_buffer_m`, `final_buffer_m` — polygon buffers (meters)
