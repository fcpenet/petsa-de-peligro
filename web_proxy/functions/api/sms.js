// Cloudflare Pages Function: adds supplementary charges from bank texts.
import { handleSms } from '../../src/sms.js';

export const onRequest = ({ request, env }) => handleSms(request, env);
