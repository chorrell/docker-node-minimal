# The builder stage has npm and a shell.
FROM node:26-slim AS builder
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev
COPY app.js ./

# The final stage has only Node.js and the application.
FROM chorrell/node-minimal:26
WORKDIR /app
COPY --from=builder /app ./
ENV NODE_ENV=production
USER 1000:1000
EXPOSE 3000
HEALTHCHECK --start-period=10s --start-interval=1s \
  CMD ["/bin/node", "-e", "fetch('http://127.0.0.1:3000/').then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1))"]
CMD ["app.js"]
