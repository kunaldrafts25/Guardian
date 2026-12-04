FROM node:22-bookworm-slim@sha256:be979e5523c76fa4d5ca4ebd3099078f220aa47ec39c48ad5b5df9314debd6eb

LABEL org.opencontainers.image.source="https://github.com/kunaldrafts25/Guardian" \
      org.opencontainers.image.description="Guardian standalone Nearby Help backend for Firebase" \
      org.opencontainers.image.licenses="MIT"

ENV NODE_ENV=production
WORKDIR /app
COPY functions/package.json functions/package-lock.json ./
RUN npm ci --omit=dev --engine-strict --ignore-scripts && npm cache clean --force
COPY functions/account_deletion.js functions/google_maps.js functions/index.js functions/nearby_push.js functions/nearby_safety.js functions/push_targets.js functions/standalone.js ./
COPY functions/circle.js functions/circle_guest.html functions/circle_guest.js functions/staffed_places.js ./

USER node
EXPOSE 8085
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s CMD ["node", "-e", "fetch('http://127.0.0.1:' + (process.env.PORT || '8085') + '/healthz').then(r=>{if(!r.ok)process.exit(1)}).catch(()=>process.exit(1))"]
CMD ["node", "standalone.js", "--host", "0.0.0.0"]
