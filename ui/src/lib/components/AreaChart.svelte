<!--
  @component
  A light inline-SVG line chart with the first series filled (live throughput, usage history). No chart library.
  Series 1 is download (chart-1), series 2 upload (chart-2), at most three. Put the current value in `current`
  ("312 Mbps") so people do not have to read the line.
-->
<script lang="ts" module>
  export interface Series {
    name: string;
    values: number[];
    current?: string;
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
    class?: string;
  }

  let { series, height = 160, max, xLabels, label, legend = true, fill = true, class: cls }: Props = $props();

  const W = 600;
  const top = $derived(max ?? Math.max(1, ...series.flatMap((s) => s.values)) * 1.1);

  function points(values: number[]): string[] {
    const n = Math.max(values.length - 1, 1);
    return values.map((v, i) => `${((i * W) / n).toFixed(1)},${(height - (v / top) * height).toFixed(1)}`);
  }

  const lines = $derived(series.slice(0, 3).map((s) => points(s.values)));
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
    {#each lines as pts, i (i)}
      {#if i === 0 && fill && pts.length > 0}
        <path d="M0,{height} L{pts.join(' L')} L{W},{height} Z" class="area" />
      {/if}
      <polyline
        points={pts.join(' ')}
        class={['line', `c${i + 1}`]}
        stroke-linejoin="round"
        vector-effect="non-scaling-stroke"
      />
    {/each}
  </svg>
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
  .axis {
    display: flex;
    justify-content: space-between;
    font-size: 11px;
    line-height: 16px;
    color: var(--ink-muted);
    font-variant-numeric: tabular-nums;
  }
</style>
