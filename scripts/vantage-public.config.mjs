// Builds the public copy of VANTAGE without editing its source. Hides the parts
// that need a service on the owner's PC. Each edit must match exactly once, so
// the build stops if the source changes underneath it.
//   cd <VANTAGE folder> && npx vite build --config <this file> --configLoader native --outDir <build folder> --emptyOutDir
import { copyFileSync } from 'node:fs';
import { join } from 'node:path';
import { createRequire } from 'node:module';
import { pathToFileURL } from 'node:url';

const root = process.cwd();
const from = createRequire(join(root, 'package.json'));
const react = (await import(pathToFileURL(from.resolve('@vitejs/plugin-react')))).default;
const about = 'Fly a jet you designed, land on Mars and track space junk. Interactive space projects built with React, Three.js, C++, Python and SQL by Desi Ramirez.';

const EDITS = {
  'src/data/workspaces.ts': [[", systems: 'Infrastructure'", '']],
  'src/views/workspaces/Engineering.tsx': [
    ['<section>\n        <h2>Local audit history</h2>', "<section style={{display:'none'}}>\n        <h2>Local audit history</h2>"],
    ['MISSION ASSURANCE / LOCAL SECURITY', 'MISSION ASSURANCE / SIMULATED'],
    ['<section><h2>Automated checks</h2>', "<section style={{display:'none'}}><h2>Automated checks</h2>"],
    ['    <SensorBench/>\n', ''],
  ],
  'src/views/lab/debris/index.tsx': [
    ['<button type="button" className="lab-btn db-enter" onClick={() => setAsking(true)}>Ask the data (AI)</button>', ''],
    ['<Analyst open={asking} onClose={() => setAsking(false)} />', ''],
  ],
  'src/views/solar/SolarView.tsx': [
    ['(Table 1) until npm run snapshot:jpl is run', '(Table 1)'],
    ["Positions: JPL Horizons, Sun-centred ecliptic J2000, stored by <code>npm run snapshot:jpl</code> and interpolated (cubic Hermite); until then planets come\n        from JPL's orbital elements (Table 1).", "Positions: approximate, from JPL's orbital elements (Table 1), Sun-centred ecliptic J2000."],
    ["published orbital elements until npm run snapshot:jpl is run", 'published orbital elements'],
  ],
};

export default {
  root,
  define: { 'import.meta.env.VITE_AIR_FEED_ORDER': '"adsb.lol"' }, // adsb.fi is for personal use only
  worker: { format: 'es' },
  plugins: [
    {
      name: 'vantage-public', enforce: 'pre',
      transform(code, id) {
        const file = Object.keys(EDITS).find((f) => id.split('?')[0].replaceAll('\\', '/').endsWith(`/${f}`));
        if (!file) return;
        let out = code.replaceAll('\r\n', '\n');
        for (const [old, now] of EDITS[file]) {
          if (out.split(old).length !== 2) throw new Error(`${file} changed; update vantage-public.config.mjs: ${old.slice(0, 60)}`);
          out = out.replace(old, () => now);
        }
        return { code: out, map: null };
      },
      transformIndexHtml: () => [
        { tag: 'meta', attrs: { name: 'description', content: about } },
        ...Object.entries({ type: 'website', url: 'https://vantage.desiramirez.com/', title: 'VANTAGE: step off Earth', description: about, image: 'https://vantage.desiramirez.com/preview.jpg' })
          .map(([k, content]) => ({ tag: 'meta', attrs: { property: `og:${k}`, content } })),
        { tag: 'meta', attrs: { name: 'twitter:card', content: 'summary_large_image' } },
      ],
      writeBundle: ({ dir }) => copyFileSync(new URL('./vantage-preview.jpg', import.meta.url), join(dir, 'preview.jpg')),
    },
    react(),
  ],
};
