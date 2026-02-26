import { useEffect, useRef, useState } from 'react'
import maplibregl from 'maplibre-gl'
import 'maplibre-gl/dist/maplibre-gl.css'

const GEOJSON_URL = `${import.meta.env.BASE_URL}data/boston_metro_economic_corridors.geojson`
const BOSTON_CENTER = [-71.06, 42.36]
const DEFAULT_ZOOM = 10

// Single style with both basemaps; we toggle visibility instead of setStyle so corridor layers are never removed
const MAP_STYLE = {
  version: 8,
  sources: {
    'basemap-carto': {
      type: 'raster',
      tiles: [
        'https://a.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}.png',
        'https://b.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}.png',
        'https://c.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}.png',
      ],
      tileSize: 256,
      attribution: '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> &copy; <a href="https://carto.com/attributions">CARTO</a>',
    },
    'basemap-osm': {
      type: 'raster',
      tiles: ['https://tile.openstreetmap.org/{z}/{x}/{y}.png'],
      tileSize: 256,
      attribution: '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>',
    },
  },
  layers: [
    { id: 'basemap-carto', type: 'raster', source: 'basemap-carto', minzoom: 0, maxzoom: 20, layout: { visibility: 'visible' } },
    { id: 'basemap-osm', type: 'raster', source: 'basemap-osm', minzoom: 0, maxzoom: 19, layout: { visibility: 'none' } },
  ],
}

export default function App() {
  const mapContainerRef = useRef(null)
  const mapRef = useRef(null)
  const tooltipRef = useRef(null)
  const geojsonRef = useRef(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState(null)
  const [featureCount, setFeatureCount] = useState(0)
  const [tooltip, setTooltip] = useState(null)
  const [basemap, setBasemap] = useState('carto')

  const addCorridorLayers = (map, geojson) => {
    if (!map.getSource('corridors')) {
      map.addSource('corridors', { type: 'geojson', data: geojson })
    }
    if (!map.getLayer('corridors-fill')) {
      map.addLayer({
        id: 'corridors-fill',
        type: 'fill',
        source: 'corridors',
        paint: { 'fill-color': '#e8a84a', 'fill-opacity': 0.22 },
      })
      map.addLayer({
        id: 'corridors-line',
        type: 'line',
        source: 'corridors',
        paint: { 'line-color': '#e8a84a', 'line-width': 2, 'line-opacity': 0.95 },
      })
      map.addLayer({
        id: 'corridors-outline',
        type: 'line',
        source: 'corridors',
        paint: { 'line-color': '#e8a84a', 'line-width': 1, 'line-opacity': 0.5, 'line-blur': 4 },
      })
    }
  }

  useEffect(() => {
    if (!mapContainerRef.current) return

    const map = new maplibregl.Map({
      container: mapContainerRef.current,
      style: MAP_STYLE,
      center: BOSTON_CENTER,
      zoom: DEFAULT_ZOOM,
    })

    map.addControl(new maplibregl.NavigationControl(), 'top-right')
    map.addControl(new maplibregl.ScaleControl({ unit: 'imperial' }), 'bottom-left')

    map.on('load', () => {
      fetch(GEOJSON_URL)
        .then((res) => {
          if (!res.ok) throw new Error('GeoJSON not found')
          return res.json()
        })
        .then((geojson) => {
          const count = geojson?.features?.length ?? 0
          setFeatureCount(count)
          geojsonRef.current = geojson

          if (count === 0) {
            setError('No corridor features in file.')
            setLoading(false)
            return
          }

          addCorridorLayers(map, geojson)

          const bbox = getBbox(geojson)
          if (bbox) {
            map.fitBounds(bbox, { padding: 48, maxZoom: 13, duration: 1200 })
          }

          const onMove = (e) => {
            if (!map.getLayer('corridors-fill')) return
            const features = map.queryRenderedFeatures(e.point, { layers: ['corridors-fill'] })
            const canvas = map.getCanvas()
            if (features.length > 0) {
              canvas.style.cursor = 'pointer'
              const props = features[0].properties
              const poiByPcat = getPoiByPcat(props)
              setTooltip({
                cluster: props.cluster,
                poi_total: props.poi_total,
                poi_by_pcat: poiByPcat,
                x: e.point.x,
                y: e.point.y,
              })
            } else {
              canvas.style.cursor = ''
              setTooltip(null)
            }
          }
          const onLeave = () => {
            map.getCanvas().style.cursor = ''
            setTooltip(null)
          }

          map.on('mousemove', onMove)
          map.getCanvas().addEventListener('mouseleave', onLeave)

          setError(null)
          setLoading(false)
        })
        .catch((err) => {
          setError(err.message || 'Failed to load corridors.')
          setLoading(false)
        })
    })

    mapRef.current = map
    return () => {
      map.remove()
      mapRef.current = null
      geojsonRef.current = null
    }
  }, [])

  // When basemap changes, toggle visibility of the two basemap layers (no setStyle = corridors stay)
  useEffect(() => {
    const map = mapRef.current
    if (!map || !map.getLayer('basemap-carto')) return
    const cartoVisible = basemap === 'carto' ? 'visible' : 'none'
    const osmVisible = basemap === 'osm' ? 'visible' : 'none'
    map.setLayoutProperty('basemap-carto', 'visibility', cartoVisible)
    map.setLayoutProperty('basemap-osm', 'visibility', osmVisible)
  }, [basemap])

  return (
    <div className="map-wrap">
      <div ref={mapContainerRef} className="map-container" />
      {loading && (
        <div className="empty-state">
          <div className="loading-spinner" />
          <h2>Loading corridors</h2>
          <p>Fetching economic corridor data…</p>
        </div>
      )}
      {!loading && error && (
        <div className="empty-state">
          <h2>No data yet</h2>
          <p>
            Run the R script to generate the corridor polygons, then refresh:
            <br />
            <code>Rscript R/get_economic_corridors.R</code>
          </p>
          <p style={{ marginTop: 12 }}>
            The app expects <code>public/data/boston_metro_economic_corridors.geojson</code>.
          </p>
        </div>
      )}
      {!loading && !error && tooltip && (
        <div
          ref={tooltipRef}
          className="tooltip"
          style={{ left: tooltip.x + 12, top: tooltip.y + 12 }}
        >
          <div className="tooltip-title">Corridor {tooltip.cluster}</div>
          <div className="tooltip-row">
            <span className="tooltip-label">POIs</span>
            <span className="tooltip-value">{tooltip.poi_total != null ? Number(tooltip.poi_total).toLocaleString() : '—'}</span>
          </div>
          {tooltip.poi_by_pcat && tooltip.poi_by_pcat.length > 0 && (
            <div className="tooltip-pcat">
              <div className="tooltip-pcat-title">By category</div>
              {tooltip.poi_by_pcat.map(({ label, n }) => (
                <div key={label} className="tooltip-row">
                  <span className="tooltip-label">{label}</span>
                  <span className="tooltip-value">{Number(n).toLocaleString()}</span>
                </div>
              ))}
            </div>
          )}
        </div>
      )}
      {!loading && !error && (
        <div className="panel">
          <h1>Boston Metro Economic Corridors</h1>
          <p className="subtitle">
            POI-derived activity clusters (HDBSCAN), excluding residential. Non-street polygons.
          </p>
          <div className="basemap-select">
            <span className="basemap-label">Basemap</span>
            <div className="basemap-options">
              <label className="basemap-option">
                <input
                  type="radio"
                  name="basemap"
                  value="carto"
                  checked={basemap === 'carto'}
                  onChange={() => setBasemap('carto')}
                />
                <span>Carto Dark Matter</span>
              </label>
              <label className="basemap-option">
                <input
                  type="radio"
                  name="basemap"
                  value="osm"
                  checked={basemap === 'osm'}
                  onChange={() => setBasemap('osm')}
                />
                <span>OpenStreetMap</span>
              </label>
            </div>
          </div>
          <div className="legend">
            <div className="legend-swatch" />
            <span>Economic corridor</span>
          </div>
          <div className="stats">
            <strong>{featureCount}</strong> corridor{featureCount !== 1 ? 's' : ''}
          </div>
        </div>
      )}
    </div>
  )
}

function getPoiByPcat(props) {
  if (!props || typeof props !== 'object') return []
  const out = []
  for (const [key, value] of Object.entries(props)) {
    if (key.startsWith('pcat_') && value != null && Number(value) > 0) {
      const label = key.replace(/^pcat_/, '').replace(/\./g, ' ')
      out.push({ label, n: value })
    }
  }
  out.sort((a, b) => Number(b.n) - Number(a.n))
  return out
}

function getBbox(geojson) {
  const features = geojson?.features
  if (!features?.length) return null
  let minLon = Infinity, minLat = Infinity, maxLon = -Infinity, maxLat = -Infinity

  const expand = (coord) => {
    const [lon, lat] = Array.isArray(coord[0]) ? coord.flat() : coord
    minLon = Math.min(minLon, lon)
    minLat = Math.min(minLat, lat)
    maxLon = Math.max(maxLon, lon)
    maxLat = Math.max(maxLat, lat)
  }

  features.forEach((f) => {
    const g = f.geometry
    if (!g?.coordinates) return
    if (g.type === 'Polygon') g.coordinates.forEach(ring => ring.forEach(expand))
    else if (g.type === 'MultiPolygon') g.coordinates.forEach(poly => poly.forEach(ring => ring.forEach(expand)))
  })

  if (minLon === Infinity) return null
  return [[minLon, minLat], [maxLon, maxLat]]
}
