# ============================================================
# Boston economic areas from FSQ POIs via Python HDBSCAN
# Areas = convex hull per cluster + 50m buffer
# (No streets)
# ============================================================

suppressPackageStartupMessages({
  library(arrow)
  library(sf)
  library(dplyr)
  library(osmdata)
  library(units)
  library(reticulate)
})

sf::sf_use_s2(FALSE)

# --------------------
# Paths
# --------------------
FSQ_DIR  <- "/data/CUS/FSQ_OS_Places/places"
OUT_GPKG <- "/data/CUS/FSQ_OS_Places/boston_hdbscan_areas_hull50m.gpkg"

# --------------------
# Parameters (tune)
# --------------------
CRS_M <- 26919  # NAD83 / UTM zone 19N (meters, Boston)

# HDBSCAN params (must be integers!)
min_cluster_size <- 200L   # bigger => fewer/larger clusters
min_samples      <- 30L    # bigger => more conservative clusters
# optional: keep only clusters with at least this many POIs (after clustering)
min_cluster_pois <- 250L

# Geometry
buffer_m <- set_units(50, "m")

# --------------------
# 1) Boston boundary from OSM
# --------------------
get_boston_boundary <- function() {
  q <- opq("Boston, Massachusetts, USA") |>
    add_osm_feature(key = "boundary", value = "administrative") |>
    add_osm_feature(key = "admin_level", value = "8")
  
  od <- tryCatch(osmdata_sf(q), error = function(e) NULL)
  
  if (!is.null(od) && nrow(od$osm_multipolygons) > 0) {
    b <- od$osm_multipolygons |>
      dplyr::filter(tolower(name) == "boston") |>
      dplyr::slice(1) |>
      st_geometry() |>
      st_as_sf() |>
      st_set_crs(4326)
    return(st_union(st_make_valid(b)))
  }
  
  # fallback bbox polygon
  bb <- getbb("Boston, Massachusetts, USA", format_out = "polygon")
  st_as_sf(st_sfc(st_polygon(list(bb[[1]]))), crs = 4326) |> st_union()
}

city_ll <- get_boston_boundary() |> st_zm(drop = TRUE, what = "ZM")
city    <- st_transform(city_ll, CRS_M) |> st_make_valid() |> st_union()
city    <- st_zm(city, drop = TRUE, what = "ZM")

# --------------------
# 2) Load FSQ Open Places from Parquet and clip to Boston
# --------------------
ds <- arrow::open_dataset(FSQ_DIR, format = "parquet")

# bbox in lon/lat for fast Arrow filter
bb_ll <- st_bbox(st_transform(st_as_sfc(st_bbox(city)), 4326))
xmin <- bb_ll["xmin"]; xmax <- bb_ll["xmax"]
ymin <- bb_ll["ymin"]; ymax <- bb_ll["ymax"]

tbl <- ds |>
  dplyr::select(fsq_place_id, name, latitude, longitude, fsq_category_labels) |>
  dplyr::filter(longitude >= xmin, longitude <= xmax,
                latitude  >= ymin, latitude  <= ymax) |>
  collect()

pois_ll <- st_as_sf(tbl, coords = c("longitude", "latitude"), crs = 4326, remove = FALSE) |>
  st_zm(drop = TRUE, what = "ZM")

pois <- st_transform(pois_ll, CRS_M) |> st_make_valid() |> st_zm(drop = TRUE, what = "ZM")

# precise clip to Boston polygon
stopifnot(nrow(pois) > 0)

message("POIs in Boston: ", nrow(pois))

# --------------------
# 3) Run Python HDBSCAN (reticulate)
# --------------------
# Assumes you've already installed python module hdbscan in reticulate env
hdbscan <- import("hdbscan")

xy <- st_coordinates(pois)

clusterer <- hdbscan$HDBSCAN(
  min_cluster_size = min_cluster_size,
  min_samples      = min_samples,
  metric           = "euclidean"
)

fit <- clusterer$fit(xy)

# Python labels: -1 = noise
pois$cluster <- as.integer(fit$labels_)

message("Clusters (including noise -1): ", length(unique(pois$cluster)))

# --------------------
# 4) Build areas: convex hull per cluster + 50m buffer
# --------------------
# drop noise
pois_c <- pois |> dplyr::filter(cluster != -1L)

# optionally drop tiny clusters
cl_sizes <- pois_c |> st_drop_geometry() |> dplyr::count(cluster, name = "n_pois")
keep <- cl_sizes |> dplyr::filter(n_pois >= min_cluster_pois) |> dplyr::pull(cluster)
pois_c <- pois_c |> dplyr::filter(cluster %in% keep)

if (nrow(pois_c) == 0) stop("No clusters left after filtering. Lower min_cluster_pois or HDBSCAN params.")

# start from buffered union of points per cluster (not hull!)
areas0 <- pois_c |>
  group_by(cluster) |>
  summarise(
    poi_total = n(),
    geom_pts  = st_union(geometry),
    .groups = "drop"
  ) |>
  mutate(
    # make a “blob” from points (small buffer), then dissolve
    geometry = st_buffer(geom_pts, dist = 15) |> st_union()
  ) |>
  st_as_sf() |>
  st_zm(drop = TRUE, what = "ZM")

# now concave-wrap each cluster polygon safely via group_modify (sf input)
areas1 <- areas0 |>
  group_by(cluster) |>
  group_modify(~{
    out <- concaveman::concaveman(.x, concavity = 2, length_threshold = 0)
    out <- st_zm(out, drop = TRUE, what = "ZM")
    out
  }) |>
  ungroup()

# IMPORTANT: ensure it's sf (some dplyr versions drop class)
areas1 <- st_as_sf(areas1)

# 3) Final buffer 50m + clip to Boston
areas <- areas1 |>
  st_buffer(dist = 50) |>
  st_make_valid() |>
  st_intersection(city) |>
  st_make_valid()

message("Areas created: ", nrow(areas))

# --------------------
# 5) Save
# --------------------
if (file.exists(OUT_GPKG)) file.remove(OUT_GPKG)
st_write(areas, OUT_GPKG, quiet = TRUE)

message("✅ Wrote: ", OUT_GPKG)
areas

mapview::mapview(areas, legend = TRUE)
