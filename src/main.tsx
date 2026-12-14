import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { ConnectKitProvider } from 'connectkit';
import React from 'react';
import ReactDOM from 'react-dom/client';
import { Toaster } from 'sonner';
import { WagmiProvider } from 'wagmi';
import App from './App';
import './index.css';
import { wagmiConfig } from './lib/wagmi';

const queryClient = new QueryClient({ defaultOptions: { queries: { refetchOnWindowFocus: false } } });

ReactDOM.createRoot(document.getElementById('root') as HTMLElement).render(
  <React.StrictMode>
    <WagmiProvider config={wagmiConfig}>
      <QueryClientProvider client={queryClient}>
        <ConnectKitProvider
          mode="dark"
          customTheme={{
            '--ck-font-family': "'DM Sans', sans-serif",
            '--ck-primary-button-background': '#acc6e9',
            '--ck-primary-button-color': '#0d1b2f',
            '--ck-body-background': '#122d45',
            '--ck-body-color': '#f9faf3',
          }}
        >
          <App />
          <Toaster theme="dark" position="bottom-right" />
        </ConnectKitProvider>
      </QueryClientProvider>
    </WagmiProvider>
  </React.StrictMode>,
);
