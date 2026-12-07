// Cloudflare Pages Function: the no-login card page at /card/<token>.
import { handleCard } from '../../src/card.js';

export const onRequest = ({ request, env, params }) =>
  handleCard(request, env, params.token);
