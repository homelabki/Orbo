// mesh (#250): `orbo.mesh` in the demo, following router/ucode/orbo-mesh.uc and router/lib/orbo/mesh.uc.
// The demo home has the stock wpad-basic-mbedtls (802.11r and k, no 802.11v, no mesh) until the `mesh`
// feature is installed; every radio's driver can mesh next to its access points.
import type { MeshStatus, UciConfig, WifiBand, WpadFeatures } from '../api/types';

export const MESH_PACKAGE = 'wpad-mesh-mbedtls';

export function wpad(meshInstalled: boolean): WpadFeatures {
  return meshInstalled
    ? { ft: true, rrm: true, wnm: true, mesh: true, package: MESH_PACKAGE, variant: 'mesh' }
    : { ft: true, rrm: true, wnm: false, mesh: false, package: 'wpad-basic-mbedtls', variant: 'basic' };
}

export function status(wireless: UciConfig | undefined, meshInstalled: boolean): MeshStatus {
  const radios = Object.values(wireless ?? {})
    .filter((s) => s['.type'] === 'wifi-device')
    .sort((a, b) => (a['.name'] < b['.name'] ? -1 : 1))
    .map((s) => ({
      radio: s['.name'],
      ...(typeof s.band === 'string' ? { band: s.band as WifiBand } : {}),
      mesh: true,
      mesh_ap: true,
    }));
  return { wpad: wpad(meshInstalled), radios, package: MESH_PACKAGE };
}
