import { describe, expect, it } from 'vitest';
import { initialConfigs } from '../../mock/fixtures';
import { freshAnonName, replay, stageOps } from '../../mock/uci';
import { portList } from '../../mock/wizard';
import { moveTo, portOrderOps } from './order';

describe('moveTo', () => {
  it('moves one item, clamped to the list', () => {
    expect(moveTo(['a', 'b', 'c'], 0, 2)).toEqual(['b', 'c', 'a']);
    expect(moveTo(['a', 'b', 'c'], 2, 0)).toEqual(['c', 'a', 'b']);
    expect(moveTo(['a', 'b', 'c'], 1, 1)).toEqual(['a', 'b', 'c']);
    expect(moveTo(['a', 'b', 'c'], 0, -1)).toEqual(['a', 'b', 'c']);
    expect(moveTo(['a', 'b', 'c'], 2, 9)).toEqual(['a', 'b', 'c']);
    expect(moveTo(['a', 'b'], 5, 0)).toEqual(['a', 'b']);
  });
});

describe('portOrderOps', () => {
  it('stages orbo.main.port_order only when the order changes', () => {
    expect(portOrderOps(['wan', 'lan1'], ['wan', 'lan1'])).toEqual([]);
    expect(portOrderOps(['wan', 'lan1'], ['lan1', 'wan'])).toEqual([
      { op: 'set', config: 'orbo', section: 'main', values: { port_order: ['lan1', 'wan'] } },
    ]);
  });

  it('round-trips through the mock ports.list (unknown devices ignored, the rest in board order)', () => {
    const c = initialConfigs();
    const board = portList(c).map((p) => p.device);
    const next = moveTo(board, board.length - 1, 0);
    const staged = stageOps(c, portOrderOps(board, next), (config, type) =>
      freshAnonName(c[config], type, 0),
    );
    expect(staged.ok).toBe(true);
    if (!staged.ok) return;
    const after = portList(replay(c, [{ ops: staged.ops }]));
    expect(after.map((p) => p.device)).toEqual(next);
    expect(after.map((p) => p.index)).toEqual(next.map((_, i) => i));

    const odd = replay(c, []);
    odd.orbo!.main!.port_order = ['nope', board[2]!];
    expect(portList(odd).map((p) => p.device)).toEqual([board[2], ...board.filter((d) => d !== board[2])]);
  });
});
