// Countries for the Wi-Fi regulatory domain (#32): ISO 3166-1 alpha-2 codes, named by the browser
// (Intl.DisplayNames), so no name table ships in the bundle.
const CODES = (
  'AD AE AL AM AR AT AU AZ BA BD BE BG BH BO BR BY CA CH CL CN CO CR CY CZ DE DK DO DZ EC EE EG ES FI FR ' +
  'GB GE GR GT HK HN HR HU ID IE IL IN IQ IR IS IT JM JO JP KE KR KW KZ LB LI LK LT LU LV MA MC MD ME MK MT ' +
  'MX MY NG NI NL NO NZ OM PA PE PH PK PL PR PT PY QA RO RS RU SA SE SG SI SK SV TH TN TR TT TW UA US UY UZ ' +
  'VE VN ZA'
).split(' ');

export interface Country {
  code: string;
  name: string;
}

/** The countries, sorted by name; `extra` (the router's current code) is added when missing. */
export function countries(extra?: string): Country[] {
  let names: Intl.DisplayNames | undefined;
  try {
    names = new Intl.DisplayNames(['en'], { type: 'region' });
  } catch {
    names = undefined;
  }
  const codes = extra && /^[A-Z]{2}$/.test(extra) && !CODES.includes(extra) ? [...CODES, extra] : CODES;
  return codes
    .map((code) => ({ code, name: names?.of(code) ?? code }))
    .sort((a, b) => a.name.localeCompare(b.name, 'en'));
}
