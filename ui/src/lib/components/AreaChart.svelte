<!--
  @component
  A light inline-SVG line chart with the first series filled (live throughput, usage history). No chart library.
  Series 1 is download (chart-1), series 2 upload (chart-2), at most three. Put the current value in `current`
  ("312 Mbps") so people do not have to read the line. A NaN value is a gap in the line (nothing measured).
  `marks` (connection quality, #254) shade stretches (`from`-`to`, 0-1 across the chart) or draw a line at `from`.
  `slide` (ms, live chart #311): each new set of values (shifted by one point) glides in from the right over that
  time instead of jumping, without any layout change; off with reduced motion.
  `tip` (opt-in, #308): a dot on each point (up to 120 per series; denser charts dot only the point picked) and a
  tooltip with `tip(i)`'s lines for the point under the pointer, tapped, or picked with the arrow keys.
-->
<script lang="ts" module>
  export interface Series {
    name: string;
    values: number[];
    current?: string;
  }

  /** A shaded stretch (outage) or, without `to`, a vertical line (failover); positions 0-1. */
  export interface Mark {
    from: number;
    to?: number;
    tone: 'danger' | 'warning';
    label: string;
  }
</script>

<script lang="ts">
  import { t } from '$i18n';

  interface Props {
    series: Series[];
    height?: number;
    max?: number;
    xLabels?: string[];
    /** Accessible description of what the chart shows. */
    label?: string;
    legend?: boolean;
    fill?: boolean;
    marks?: Mark[];
    /** Glide each update in from the right over this many ms (one point per update). 0: off. */
    slide?: number;
    /** Tooltip lines of point `i` (dots and tooltips on, #308). */
    tip?: (i: number) => string[];
    class?: string;
  }

  let {
    series,
    height = 160,
    max,
    xLabels,
    label,
    legend = true,
    fill = true,
    marks = [],
    slide = 0,
    tip,
    class: cls,
  }: Props = $props();

  // Sliding live chart (#311): the lines are clipped to the plot and moved one point to the left.
  const uid = $props.id();
  let plot: SVGGElement | undefined = $state();

  const W = 600;
  const top = $derived(max ?? Math.max(1, ...series.flatMap((s) => s.values.filter(Number.isFinite))) * 1.1);

  /** Points of a series; null for a value that is not a number (a gap). */
  function points(values: number[]): (string | null)[] {
    const n = Math.max(values.length - 1, 1);
    return values.map((v, i) =>
      Number.isFinite(v) ? `${((i * W) / n).toFixed(1)},${(height - (v / top) * height).toFixed(1)}` : null,
    );
  }

  /** SVG path through the points, a new segment after each gap. */
  function path(pts: (string | null)[]): string {
    let d = '';
    let pen = false;
    for (const p of pts) {
      if (p === null) pen = false;
      else {
        d += `${pen ? 'L' : 'M'}${p} `;
        pen = true;
      }
    }
    return d.trim();
  }

  const lines = $derived(series.slice(0, 3).map((s) => points(s.values)));
  $effect(() => {
    const n = lines[0]?.length ?? 0;
    if (!slide || !plot || n < 2 || typeof plot.animate !== 'function') return;
    if (typeof matchMedia === 'function' && matchMedia('(prefers-reduced-motion: reduce)').matches) return;
    const a = plot.animate(
      [{ transform: `translateX(${(W / (n - 1)).toFixed(2)}px)` }, { transform: 'translateX(0)' }],
      { duration: slide, easing: 'linear' },
    );
    return () => a.cancel();
  });

  // dots and tooltips (#308)
  let active = $state<number | null>(null);
  const count = $derived(series[0]?.values.length ?? 0);
  const xf = (i: number) => (count > 1 ? i / (count - 1) : 0);
  const tipLines = $derived(active === null || !tip ? null : tip(active));
  const pick = (i: number) => (active = Math.min(count - 1, Math.max(0, i)));
  function move(e: PointerEvent) {
    const r = (e.currentTarget as HTMLElement).getBoundingClientRect();
    pick(Math.round(((e.clientX - r.left) / r.width) * (count - 1)));
  }
  function key(e: KeyboardEvent) {
    const d = { ArrowLeft: -1, ArrowRight: 1 }[e.key];
    if (d) {
      e.preventDefault();
      pick((active ?? count) + d);
    }
  }
  const summary = $derived(
    [label ?? t('chart.label'), ...series.map((s) => (s.current ? `${s.name} ${s.current}` : s.name))].join(
      ', ',
    ),
  );
</script>

<figure class={['chart', cls]}>
  {#if legend && series.length > 0}
    <div class="legend">
      {#each series.slice(0, 3) as s, i (s.name)}
        <span class="key">
          <span class={['swatch', `c${i + 1}`]}></span>{s.name}
          {#if s.current}<strong class="num">{s.current}</strong>{/if}
        </span>
      {/each}
    </div>
  {/if}
  <div class="plot">
    <svg
      viewBox="0 0 {W} {height}"
      preserveAspectRatio="none"
      style:height="{height}px"
      role="img"
      aria-label={summary}
    >
      {#each [0, 0.5, 1] as f (f)}
        <line x1="0" x2={W} y1={f * height} y2={f * height} class="grid" vector-effect="non-scaling-stroke" />
      {/each}
      {#each marks as m, i (i)}
        {#if m.to !== undefined}
          <rect
            x={m.from * W}
            y="0"
            width={Math.max((m.to - m.from) * W, 2)}
            {height}
            class={['band', m.tone]}
          >
            <title>{m.label}</title>
          </rect>
        {:else}
          <line
            x1={m.from * W}
            x2={m.from * W}
            y1="0"
            y2={height}
            class={['mark', m.tone]}
            vector-effect="non-scaling-stroke"
          >
            <title>{m.label}</title>
          </line>
        {/if}
      {/each}
      {#if slide}
        <clipPath id="{uid}-clip"><rect x="0" y="-4" width={W} height={height + 8} /></clipPath>
      {/if}
      <g clip-path={slide ? `url(#${uid}-clip)` : undefined}>
        <g bind:this={plot}>
          {#each lines as pts, i (i)}
            {const shown = $derived(pts.filter((p) => p !== null))}
            {#if i === 0 && fill && shown.length > 0}
              <path
                d="M{shown[0]!.split(',')[0]},{height} L{shown.join(' L')} L{shown
                  .at(-1)!
                  .split(',')[0]},{height} Z"
                class="area"
              />
            {/if}
            <path
              d={path(pts)}
              class={['line', `c${i + 1}`]}
              stroke-linejoin="round"
              vector-effect="non-scaling-stroke"
            />
          {/each}
        </g>
      </g>
    </svg>
    {#if tip && count}
      <div
        class="hit"
        role="slider"
        tabindex="0"
        aria-label={summary}
        aria-valuemax={count - 1}
        aria-valuenow={active ?? count - 1}
        aria-valuetext={tipLines?.join(', ')}
        onpointermove={move}
        onpointerdown={move}
        onpointerleave={(e) => e.pointerType !== 'touch' && (active = null)}
        onfocus={() => active ?? pick(count - 1)}
        onblur={() => (active = null)}
        onkeydown={key}
      >
        {#each series.slice(0, 3) as s, k (k)}
          {#each s.values as v, i (i)}
            {#if Number.isFinite(v) && (i === active || count <= 120)}
              <span
                class={['dot', i === active && 'on']}
                style:color="var(--chart-{k + 1})"
                style:left="{xf(i) * 100}%"
                style:top="{height - (v / top) * height}px"
              ></span>
            {/if}
          {/each}
        {/each}
        {#if tipLines && active !== null}
          <div class="tip" style:left="{xf(active) * 100}%" style:translate="-{xf(active) * 100}%">
            {#each tipLines as l, i (i)}<div>{l}</div>{/each}
          </div>
        {/if}
      </div>
    {/if}
  </div>
  {#if xLabels}
    <div class="axis" aria-hidden="true">
      {#each xLabels as l, i (i)}<span>{l}</span>{/each}
    </div>
  {/if}
</figure>

<style>
  .chart {
    display: flex;
    flex-direction: column;
    gap: 6px;
    margin: 0;
  }
  .plot {
    position: relative;
  }
  .hit {
    position: absolute;
    inset: 0;
    touch-action: pan-y;
  }
  .dot {
    position: absolute;
    width: 6px;
    height: 6px;
    margin: -3px 0 0 -3px;
    border-radius: 50%;
    background: var(--surface);
    border: 1.5px solid;
    box-sizing: border-box;
    pointer-events: none;
  }
  .on {
    background: currentColor;
    scale: 1.6;
  }
  .tip {
    position: absolute;
    bottom: calc(100% + 6px);
    z-index: 5;
    padding: 6px 8px;
    border-radius: 6px;
    background: var(--ink);
    color: var(--surface);
    font-size: 12px;
    line-height: 16px;
    white-space: nowrap;
    font-variant-numeric: tabular-nums;
    pointer-events: none;
  }
  .tip :first-child {
    font-weight: 600;
  }
  svg {
    width: 100%;
    display: block;
    overflow: visible;
  }
  .legend {
    display: flex;
    flex-wrap: wrap;
    gap: 14px;
    font-size: 13px;
    line-height: 18px;
  }
  .key {
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .swatch {
    width: 10px;
    height: 10px;
    border-radius: 3px;
  }
  .swatch.c1 {
    background: var(--chart-1);
  }
  .swatch.c2 {
    background: var(--chart-2);
  }
  .swatch.c3 {
    background: var(--chart-3);
  }
  .grid {
    stroke: var(--chart-grid);
    stroke-width: 1;
  }
  .area {
    fill: var(--chart-1);
    fill-opacity: 0.12;
  }
  .line {
    fill: none;
    stroke-width: 2;
  }
  .line.c1 {
    stroke: var(--chart-1);
  }
  .line.c2 {
    stroke: var(--chart-2);
  }
  .line.c3 {
    stroke: var(--chart-3);
  }
  .band {
    fill-opacity: 0.16;
  }
  .band.danger {
    fill: var(--danger);
  }
  .band.warning {
    fill: var(--warning);
  }
  .mark {
    stroke-width: 2;
    stroke-dasharray: 4 3;
  }
  .mark.danger {
    stroke: var(--danger);
  }
  .mark.warning {
    stroke: var(--warning);
  }
  .axis {
    display: flex;
    justify-content: space-between;
    font-size: 11px;
    line-height: 16px;
    color: var(--ink-muted);
    font-variant-numeric: tabular-nums;
  }
</style>
