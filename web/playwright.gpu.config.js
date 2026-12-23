import { defineConfig } from '@playwright/test';
export default defineConfig({
  testDir:'./tests',testMatch:'gpu.spec.js',workers:1,
  use:{baseURL:'http://127.0.0.1:4173',headless:process.env.MARKIT_GPU_HEADLESS === '1'},
  webServer:{command:'node tests/serve.mjs',port:4173,reuseExistingServer:true}
});
