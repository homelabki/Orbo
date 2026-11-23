// Wi-Fi passwords the family can type (#32): three short words and four digits, like
// "maple-harbor-otter-7319". 256³ × 10,000 ≈ 2^37 combinations, picked with the browser's CSPRNG
// (two words would be only 2^29, too few against offline WPA2 guessing).

const WORDS = (
  'acorn amber anchor apple arrow aspen atlas autumn badger bamboo banjo barley basil beacon beaver berry ' +
  'birch bison blossom bluff bonfire breeze brook bubble butter cabin cactus camel candle canoe canyon cedar ' +
  'cherry chestnut cider cinder clover cobalt comet copper coral cotton cougar crane creek cricket crystal ' +
  'daisy dawn delta denim desert dolphin dove dragon drift dune eagle ember falcon fern fiddle field finch ' +
  'fjord flame flint forest fossil fox frost galaxy garden garnet gecko ginger glacier globe granite grape ' +
  'gravel grove gull harbor harvest hazel heron hickory honey horizon husky iris island ivory jade jasper ' +
  'juniper kayak kettle kiwi koala lagoon lantern lark lava lemon lilac linen lotus lunar lynx magnet ' +
  'mango maple marble meadow melon mesa meteor mint mirror misty moose mosaic moss nectar nimbus nutmeg ' +
  'oak oasis ocean olive onyx orbit orchid otter owl paddle panda papaya pebble pecan pepper petal pilot ' +
  'pine planet plum polar poppy prairie puffin quartz quill rabbit radish rain raven reef ridge river ' +
  'robin rocket rose ruby saffron sage salmon sandy scarlet shadow shell sierra silver sky slate snow ' +
  'sparrow spruce squash star stone storm sugar summit sunny swan thistle thunder tide tiger timber topaz ' +
  'trail tulip tundra turtle valley velvet violet walnut walrus willow window winter wolf wren yarrow zebra ' +
  'zephyr acre bay beetle blaze cove crest dusk echo elm glade haven hill knoll lake lime marsh moon ' +
  'north opal peak pond quail sail seal shore south spark spring stream sun swift trout vale wave ' +
  'west wild wind ash bloom cliff dew fig gale kelp lily nova'
).split(' ');

function random(n: number): number {
  const a = new Uint32Array(1);
  const limit = Math.floor(0x1_0000_0000 / n) * n;
  do crypto.getRandomValues(a);
  while (a[0]! >= limit);
  return a[0]! % n;
}

/** A new password, e.g. "maple-harbor-otter-7319". */
export function generatePassword(): string {
  const words: string[] = [];
  while (words.length < 3) {
    const w = WORDS[random(WORDS.length)]!;
    if (!words.includes(w)) words.push(w);
  }
  return `${words.join('-')}-${String(random(10_000)).padStart(4, '0')}`;
}

/** Rough strength 0–4 for the meter: length first, a little credit for variety. */
export function strength(key: string): 0 | 1 | 2 | 3 | 4 {
  if (key.length < 8) return 0;
  const classes = [/[a-z]/, /[A-Z]/, /\d/, /[^A-Za-z0-9]/].filter((r) => r.test(key)).length;
  const score = (key.length >= 12 ? 2 : 1) + (key.length >= 16 ? 1 : 0) + (classes >= 3 ? 1 : 0);
  return Math.min(4, classes === 1 ? score - 1 : score) as 0 | 1 | 2 | 3 | 4;
}

export { WORDS };
