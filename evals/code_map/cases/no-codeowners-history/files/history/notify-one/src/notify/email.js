// Builds the text of a message. Sending is done by another service.
function formatMessage(to, subject, body) {
  return { to, subject, body: body.trim() };
}

module.exports = { formatMessage };

// body is trimmed
