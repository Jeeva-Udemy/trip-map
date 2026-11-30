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
        ALLOWED_ORIGINS: { value: process.env.ALLOWED_ORIGINS, required: false, onUndefined: 'skip' },
      },
    },
  },
  buckets: {
    media: { access: 'private' }, // photos & videos; shown through short-lived signed links
  },
});
