FROM node:22-alpine
ENV NODE_ENV=production DATABASE_DIR=/app/database
WORKDIR /app
COPY package.json package-lock.json* ./
RUN npm install --omit=dev
COPY src ./src
COPY scripts ./scripts
COPY eastern-erp/database ./database
EXPOSE 8080
CMD ["sh","-c","npm run migrate && node src/server.js"]