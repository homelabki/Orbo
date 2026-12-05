// What a Wi-Fi join QR code says (#32); $lib/qr draws it.

/**
 * `WIFI:` payload for joining by QR (special characters escaped as the format asks). WPA3/WPA2 mixed is
 * announced as `WPA` so phones without WPA3 support still join; WPA3 only as `SAE`.
 */
export function wifiPayload(ssid: string, encryption: string, key?: string): string {
  const esc = (s: string) => s.replace(/([\\;,:"])/g, '\\$1');
  if (encryption === 'none') return `WIFI:T:nopass;S:${esc(ssid)};;`;
  return `WIFI:T:${encryption === 'sae' ? 'SAE' : 'WPA'};S:${esc(ssid)};P:${esc(key ?? '')};;`;
}
