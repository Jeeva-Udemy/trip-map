// Neon project config: the backend function + the bucket for photos/videos.
// Values come from the environment at deploy time (GitHub Actions secrets / variables), never from this file.
import { defineConfig } from '@neon/config/v1';

export default defineConfig({
  functions: {
    // slug "api" → URL https://<branch_id>-api.compute.<cell>.<region>.aws.neon.tech/
    api: {
      name: 'Tour Guide API',
      source: './functions/api.ts',
      env: {
        ADMIN_EMAILS: { value: process.env.ADMIN_EMAILS, required: true },
        GOOGLE_CLIENT_IDS: { value: process.env.GOOGLE_CLIENT_IDS, required: true },
        TOMTOM_KEY: { value: process.env.TOMTOM_KEY, required: false, onUndefined: 'skip' },
        // optional: the web site your TomTom key is limited to (default: the GitHub Pages address)
        TOMTOM_REFERER: { value: process.env.TOMTOM_REFERER || undefined, required: false, onUndefined: 'skip' },
        // the Google map for admins (Map Tiles, Places (New) and Routes APIs), and the most pictures of it in 24 hours
        GOOGLE_MAPS_KEY: { value: process.env.GOOGLE_MAPS_KEY, required: false, onUndefined: 'skip' },
        GOOGLE_TILES_PER_DAY: { value: process.env.GOOGLE_TILES_PER_DAY, required: false, onUndefined: 'skip' },
        // web sites allowed to call the API from a browser (required: with it missing every site would be allowed)
        ALLOWED_ORIGINS: { value: process.env.ALLOWED_ORIGINS, required: true },
        // signs app passes (TomTom proxy, private photos) and trip video tickets
        APP_SECRET: { value: process.env.APP_SECRET, required: true },
        // trip video subscriptions (Razorpay payment links) — optional until you want to take payments
        RAZORPAY_KEY_ID: { value: process.env.RAZORPAY_KEY_ID, required: false, onUndefined: 'skip' },
        RAZORPAY_KEY_SECRET: { value: process.env.RAZORPAY_KEY_SECRET, required: false, onUndefined: 'skip' },
        RAZORPAY_WEBHOOK_SECRET: { value: process.env.RAZORPAY_WEBHOOK_SECRET, required: false, onUndefined: 'skip' },
        VIDEO_PRICE_INR: { value: process.env.VIDEO_PRICE_INR, required: false, onUndefined: 'skip' },
        VIDEO_DAYS: { value: process.env.VIDEO_DAYS, required: false, onUndefined: 'skip' },
      },
    },
  },
  buckets: {
    media: { access: 'private' }, // photos & videos; shown through short-lived signed links
  },
});
