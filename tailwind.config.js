/** @type {import('tailwindcss').Config} */
export default {
  content: ['./index.html', './src/**/*.{ts,tsx}'],
  theme: {
    extend: {
      fontFamily: {
        display: ['"Space Grotesk"', 'sans-serif'],
        sans: ['"DM Sans"', 'sans-serif'],
        mono: ['"JetBrains Mono"', 'Menlo', 'monospace'],
      },
      colors: {
        bg: '#0d1b2f',
        ink: '#f9faf3',
        'ink-2': '#e3ecf9',
        muted: '#cbd5e1',
        subtle: '#94a3b8',
        accent: '#acc6e9',
        'accent-hover': '#cbdbf2',
        success: '#8dd89f',
        danger: '#e86d7a',
        warn: '#f0c674',
      },
    },
  },
  plugins: [],
};
