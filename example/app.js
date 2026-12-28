const express = require("express");

const app = express();

app.get("/", (request, response) => {
  response.type("text").send(`Hello from Node.js ${process.version}`);
});

const server = app.listen(3000, (error) => {
  if (error) throw error;
  console.log("Listening on port 3000");
});

// Node.js is process 1 in the container. Linux does not stop process 1 on
// SIGTERM or SIGINT unless the process has a handler for the signal.
for (const signal of ["SIGTERM", "SIGINT"]) {
  process.on(signal, () => {
    server.close();
    server.closeAllConnections();
  });
}
