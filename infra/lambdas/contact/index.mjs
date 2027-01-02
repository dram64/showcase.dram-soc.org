import { SESClient, SendEmailCommand } from "@aws-sdk/client-ses";
import { DynamoDBClient } from "@aws-sdk/client-dynamodb";
import { DynamoDBDocumentClient, PutCommand, UpdateCommand } from "@aws-sdk/lib-dynamodb";
import { createHash, randomUUID } from "node:crypto";

const ses = new SESClient({});
const ddb = DynamoDBDocumentClient.from(new DynamoDBClient({}));

const {
  RECIPIENT_EMAIL,
  SENDER_EMAIL,
  TABLE_NAME,
} = process.env;

function json(statusCode, body) {
  return {
    statusCode,
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  };
}

function sanitize(str) {
  return String(str || "").slice(0, 4000).replace(/[\r\n]{3,}/g, "\n\n");
}

function isValidEmail(str) {
  return /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(String(str || ""));
}

// Flood limits. Counters live in the messages table and delete themselves.
const MAX_BODY = 20000;
const PER_SENDER_PER_HOUR = 5;
const TOTAL_PER_DAY = 50;

async function count(id, seconds) {
  const out = await ddb.send(new UpdateCommand({
    TableName: TABLE_NAME,
    Key: { id },
    UpdateExpression: "ADD hits :one SET expiresAt = if_not_exists(expiresAt, :end)",
    ExpressionAttributeValues: { ":one": 1, ":end": Math.floor(Date.now() / 1000) + seconds },
    ReturnValues: "UPDATED_NEW",
  }));
  return out.Attributes.hits;
}

// A sender over their limit never uses up the daily total for everyone else.
async function overLimit(ip, now) {
  try {
    const sender = createHash("sha256").update(ip).digest("hex").slice(0, 24);
    const hour = now.slice(0, 13);
    if (await count(`limit#${hour}#${sender}`, 7200) > PER_SENDER_PER_HOUR) return true;
    return await count(`limit#${now.slice(0, 10)}#all`, 172800) > TOTAL_PER_DAY;
  } catch (err) {
    console.error("Limit check failed", err);
    return false;
  }
}

export async function handler(event) {
  if (String(event.body || "").length > MAX_BODY) return json(413, { error: "Message is too long." });

  let payload;
  try {
    payload = JSON.parse(event.body || "{}");
  } catch {
    return json(400, { error: "Invalid JSON" });
  }

  const name    = sanitize(payload.name).slice(0, 120);
  const email   = sanitize(payload.email).slice(0, 200);
  const subject = sanitize(payload.subject).slice(0, 200);
  const body    = sanitize(payload.body);
  const hp      = String(payload.website || "");

  if (hp.length > 0)         return json(200, { ok: true });
  if (!name || !email || !body) return json(400, { error: "Missing required fields." });
  if (!isValidEmail(email))     return json(400, { error: "Invalid email address." });

  const id = randomUUID();
  const receivedAt = new Date().toISOString();

  if (await overLimit(event.requestContext?.http?.sourceIp || "unknown", receivedAt)) {
    return json(429, { error: "Too many messages. Please email instead." });
  }

  try {
    await ddb.send(new PutCommand({
      TableName: TABLE_NAME,
      Item: { id, name, email, subject, body, receivedAt },
    }));
  } catch (err) {
    console.error("DDB write failed", err);
  }

  try {
    await ses.send(new SendEmailCommand({
      Source: SENDER_EMAIL,
      Destination: { ToAddresses: [RECIPIENT_EMAIL] },
      ReplyToAddresses: [email],
      Message: {
        Subject: { Data: `[dram-soc.org] ${subject || "Contact form"}`, Charset: "UTF-8" },
        Body: {
          Text: {
            Charset: "UTF-8",
            Data: [
              `New message from ${name} <${email}>`,
              `Received: ${receivedAt}`,
              `ID: ${id}`,
              ``,
              body,
            ].join("\n"),
          },
        },
      },
    }));
  } catch (err) {
    console.error("SES send failed", err);
    return json(502, { error: "Could not send message. Try again shortly." });
  }

  return json(200, { ok: true });
}
