# ============================================================
# Boston metro economic corridors from Foursquare POIs
# HDBSCAN clusters -> polygons (no streets). Residential POIs excluded.
# ============================================================

suppressPackageStartupMessages({
  library(sf)
  library(dplyr)
  library(readr)
  library(osmdata)
  library(units)
  library(reticulate)
  library(concaveman)
})

sf::sf_use_s2(FALSE)

# --------------------
# Paths (set project root or use absolute paths)
# --------------------
PROJECT_ROOT <- getwd()
if (basename(PROJECT_ROOT) == "R") PROJECT_ROOT <- dirname(PROJECT_ROOT)
FSQ_CSV   <- file.path(PROJECT_ROOT, "data", "14460_foursquare_verified.csv")
OUT_GPKG  <- file.path(PROJECT_ROOT, "data", "boston_metro_economic_corridors.gpkg")
OUT_GEOJSON <- file.path(PROJECT_ROOT, "public", "data", "boston_metro_economic_corridors.geojson")

# --------------------
# Parameters (tune)
# --------------------
# To split up large corridors: (1) use cluster_selection_method = "leaf" for more
# clusters in one pass, and/or (2) enable do_subcluster and set max_pois_per_corridor
# so big clusters are re-clustered with smaller min_cluster_size.
CRS_M <- 26919L   # NAD83 / UTM zone 19N (meters, Boston)

# HDBSCAN (first pass)
min_cluster_size <- 100L # min number of POIs in a cluster
min_samples      <- 20L
# "eom" = fewer, larger clusters; "leaf" = more, smaller clusters (splits up big blobs)
cluster_selection_method <- "leaf"   # try "leaf" to split large corridors
min_cluster_pois <- 50L
inner_buffer_m   <- 15
final_buffer_m   <- 50

# Optional: sub-cluster large corridors (run HDBSCAN again on clusters that are too big)
do_subcluster          <- TRUE
max_pois_per_corridor  <- 1500L    # split clusters with more POIs than this
sub_min_cluster_size   <- 80L      # smaller => more sub-corridors
sub_min_samples        <- 15L

# --------------------
# 1) Load POIs from CSV; study area = bbox of data (metro extent)
# --------------------
message("Reading POIs from: ", FSQ_CSV)
tbl <- read_delim(FSQ_CSV, delim = "|", quote = "\"", show_col_types = FALSE)
tbl <- tbl |> filter(!is.na(lon), !is.na(lat))

pois_ll <- st_as_sf(tbl, coords = c("lon", "lat"), crs = 4326, remove = FALSE)
pois_ll <- st_zm(pois_ll, drop = TRUE, what = "ZM")

# Study area: bbox of data (metro extent)
study_ll <- st_as_sfc(st_bbox(pois_ll), crs = 4326)
study_m  <- st_transform(study_ll, CRS_M) |> st_make_valid()
study_m  <- st_union(st_geometry(st_as_sf(study_m)))

pois <- st_transform(pois_ll, CRS_M) |> st_make_valid()
pois <- st_zm(pois, drop = TRUE, what = "ZM")

message("POIs loaded: ", nrow(pois))

# --------------------
# 2) Drop residential POIs (economic activity only)
# --------------------
pois <- pois |> filter(tolower(trimws(pcat)) != "residence")
n_pois_input <- nrow(pois)
message("POIs after dropping residential: ", n_pois_input)
if (n_pois_input == 0) stop("No POIs left after removing residential. Check pcat column.")

# --------------------
# 3) HDBSCAN (reticulate + Python hdbscan)
# --------------------
hdbscan_mod <- tryCatch(import("hdbscan"), error = function(e) {
  stop("Python hdbscan not found. In R: reticulate::py_install(\"hdbscan\")", call. = FALSE)
})
xy <- st_coordinates(pois)
clusterer <- hdbscan_mod$HDBSCAN(
  min_cluster_size = min_cluster_size,
  min_samples      = min_samples,
  metric           = "euclidean",
  cluster_selection_method = cluster_selection_method
)
fit <- clusterer$fit(xy)
pois$cluster <- as.integer(fit$labels_)
message("Clusters (including noise -1): ", length(unique(pois$cluster)))

# --------------------
# 4) Drop noise and optionally small clusters
# --------------------
pois_c <- pois |> filter(cluster != -1L)
cl_sizes <- pois_c |> st_drop_geometry() |> count(cluster, name = "n_pois")
keep <- cl_sizes |> filter(n_pois >= min_cluster_pois) |> pull(cluster)
pois_c <- pois_c |> filter(cluster %in% keep)
if (nrow(pois_c) == 0) stop("No clusters left after filtering. Lower min_cluster_pois or HDBSCAN params.")
message("Clusters kept: ", nrow(cl_sizes |> filter(cluster %in% keep)))

# --------------------
# 4b) Optional: split large clusters (re-run HDBSCAN on big corridors)
# --------------------
if (do_subcluster && any(cl_sizes$n_pois > max_pois_per_corridor)) {
  to_split <- cl_sizes |> filter(n_pois > max_pois_per_corridor) |> pull(cluster)
  # New IDs: parent * 1e6 + sub_id to avoid collisions
  max_orig <- max(pois_c$cluster)
  sub_clusterer <- hdbscan_mod$HDBSCAN(
    min_cluster_size = sub_min_cluster_size,
    min_samples      = sub_min_samples,
    metric           = "euclidean",
    cluster_selection_method = "eom"
  )
  for (parent_id in to_split) {
    idx <- pois_c$cluster == parent_id
    sub_xy <- st_coordinates(pois_c[idx, ])
    fit_sub <- sub_clusterer$fit(sub_xy)
    sub_labs <- as.integer(fit_sub$labels_)
    n_sub <- length(unique(sub_labs[sub_labs != -1L]))
    if (n_sub <= 1L) next  # no split happened, keep original
    # New IDs: parent_id * 1e6 + (1, 2, ...) per sub-cluster; noise (-1) -> base+0
    base <- as.integer(parent_id * 1e6)
    sub_uniq <- sort(unique(sub_labs))
    sub_uniq <- sub_uniq[sub_uniq != -1L]
    new_ids <- integer(length(sub_labs))
    new_ids[sub_labs == -1L] <- base
    for (i in seq_along(sub_uniq)) {
      new_ids[sub_labs == sub_uniq[i]] <- base + i
    }
    pois_c$cluster[idx] <- new_ids
  }
  # Drop sub-clusters that are too small
  cl_sizes <- pois_c |> st_drop_geometry() |> count(cluster, name = "n_pois")
  keep <- cl_sizes |> filter(n_pois >= min_cluster_pois) |> pull(cluster)
  pois_c <- pois_c |> filter(cluster %in% keep)
  message("After sub-clustering: ", nrow(pois_c), " POIs in ", dplyr::n_distinct(pois_c$cluster), " clusters")
  cl_sizes <- pois_c |> st_drop_geometry() |> count(cluster, name = "n_pois")
}

# --------------------
# 4c) Summary: where POIs went, and distribution of cluster sizes
# --------------------
n_clusters <- nrow(cl_sizes)
n_pois_in_clusters <- sum(cl_sizes$n_pois)
n_noise <- sum(pois$cluster == -1L)
n_dropped_small_or_sub <- n_pois_input - n_noise - n_pois_in_clusters
pct_retained <- round(100 * n_pois_in_clusters / n_pois_input, 1)

message("")
message("=== Where did the POIs go? ===")
message("POIs (after dropping residential): ", n_pois_input)
message("  -> Noise (HDBSCAN label -1):         ", n_noise, " (", round(100 * n_noise / n_pois_input, 1), "%)")
message("  -> Dropped (small or sub-clusters): ", n_dropped_small_or_sub, " (", round(100 * n_dropped_small_or_sub / n_pois_input, 1), "%)")
message("  -> In final corridors:               ", n_pois_in_clusters, " (", pct_retained, "%)")
message("")
message("To retain more POIs: lower min_cluster_size/min_samples (less noise),")
message("or lower min_cluster_pois (keep smaller clusters).")
message("")
message("=== Cluster summary ===")
message("Clusters: ", n_clusters)
message("Total POIs in clusters: ", n_pois_in_clusters)
message("")
message("POIs per cluster — summary:")
print(summary(cl_sizes$n_pois))
message("")
message("Distribution of cluster sizes (POI count):")
breaks <- c(0, 250, 500, 1000, 1500, 2500, 5000, Inf)
labs <- c("≤250", "250-500", "500-1k", "1k-1.5k", "1.5k-2.5k", "2.5k-5k", "5k+")
binned <- cut(cl_sizes$n_pois, breaks = breaks, labels = labs, include.lowest = TRUE)
dist_tbl <- as.data.frame(table(POI_range = binned))
names(dist_tbl)[2] <- "n_clusters"
print(dist_tbl)
message("")

# --------------------
# 5) Polygonize each cluster
# --------------------
areas0 <- pois_c |>
  group_by(cluster) |>
  summarise(
    poi_total = n(),
    geom_pts  = st_union(geometry),
    .groups = "drop"
  ) |>
  mutate(
    geometry = st_buffer(geom_pts, dist = inner_buffer_m) |> st_union()
  ) |>
  st_as_sf() |>
  st_zm(drop = TRUE, what = "ZM")

areas1 <- areas0 |>
  group_by(cluster) |>
  group_modify(~ {
    out <- concaveman::concaveman(.x, concavity = 2, length_threshold = 0)
    out <- st_zm(out, drop = TRUE, what = "ZM")
    out
  }) |>
  ungroup()
areas1 <- st_as_sf(areas1)

areas <- areas1 |>
  st_buffer(dist = final_buffer_m) |>
  st_make_valid() |>
  st_intersection(study_m) |>
  st_make_valid()

# Attach POI count and POI counts by pcat for web app tooltips
areas <- areas |>
  left_join(
    areas0 |> st_drop_geometry() |> select(cluster, poi_total),
    by = "cluster"
  )

# POIs by pcat per cluster (wide: one column per pcat)
by_pcat <- pois_c |>
  st_drop_geometry() |>
  count(cluster, pcat, name = "n_pois")
by_pcat$pcat_key <- paste0("pcat_", make.names(as.character(by_pcat$pcat)))
by_pcat <- by_pcat |> group_by(cluster, pcat_key) |> summarise(n_pois = sum(n_pois), .groups = "drop")
by_pcat_wide <- reshape(
  as.data.frame(by_pcat)[, c("cluster", "pcat_key", "n_pois")],
  idvar = "cluster", timevar = "pcat_key", direction = "wide", v.names = "n_pois"
)
names(by_pcat_wide)[-1] <- sub("^n_pois\\.", "", names(by_pcat_wide)[-1])
# Fill NA (category absent in cluster) with 0
by_pcat_wide[is.na(by_pcat_wide)] <- 0
areas <- areas |> left_join(by_pcat_wide, by = "cluster")

message("Areas created: ", nrow(areas))

# --------------------
# 6) Save (GeoPackage + GeoJSON for web app)
# --------------------
if (file.exists(OUT_GPKG)) file.remove(OUT_GPKG)
st_write(areas, OUT_GPKG, quiet = TRUE)
message("Wrote: ", OUT_GPKG)

dir.create(dirname(OUT_GEOJSON), recursive = TRUE, showWarnings = FALSE)
areas_ll <- st_transform(areas, 4326)
if (file.exists(OUT_GEOJSON)) file.remove(OUT_GEOJSON)
st_write(areas_ll, OUT_GEOJSON, quiet = TRUE, delete_dsn = TRUE)
message("Wrote: ", OUT_GEOJSON)

# Optional: interactive map (uncomment if mapview installed)
# mapview::mapview(areas, legend = TRUE)

invisible(areas)
