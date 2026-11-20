// Sends "a Slack task is due" (and the silent "something changed" wake-up) to your iPhone through
// Apple's push service (APNs), from the same
// team key as Apollo's (APNS_KEY, APNS_KEY_ID secrets; one key serves every app in the team).
//
// Apple only sees that a task is due and its ID: the title is filled in on the iPhone by Rover's
// notification extension (RoverNotifications), which fetches the task from this Worker.

const HOSTS = { production: "https://api.push.apple.com", sandbox: "https://api.sandbox.push.apple.com" };

let signed = null; // { jwt, expiry }, reused for 40 minutes: APNs refuses fresh tokens more often than every 20.

/** The alert for a task coming due; its identifier matches the app's own ("due.slack:<id>"). */
export function dueAlert(id) {
  return {
    id: `due.slack:${id}`,
    payload: {
      aps: {
        alert: { title: "A Slack task is due", body: "Open Rover to see it." },
        sound: "default",
        "mutable-content": 1,
        "thread-id": "slack",
      },
      source: "slack",
      item: id,
    },
  };
}

/**
 * A silent push: wakes Rover on the iPhone in the background for a few seconds, so it fetches
 * every source again and sets the badge to match. Shows nothing.
 */
export function wake() {
  return { background: true, payload: { aps: { "content-available": 1 } } };
}

/**
 * @param device { token, environment } as the app registered it; `environment` is updated when
 *   the other one turns out to be right.
 * @returns "sent", "gone" (the device unregistered; forget it), or throws.
 */
export async function send(env, device, { id, payload, background }) {
  let response = await post(env, device.environment, device.token, id, payload, background);
  let why = response.ok ? "" : await reason(response);
  if (response.status === 400 && why === "BadDeviceToken") {
    // A development build's token sent to production, or the other way round.
    const other = device.environment === "production" ? "sandbox" : "production";
    response = await post(env, other, device.token, id, payload, background);
    why = response.ok ? "" : await reason(response);
    if (response.ok) device.environment = other;
  }
  if (response.ok) return "sent";
  if (response.status === 410 || why === "BadDeviceToken" || why === "DeviceTokenNotForTopic") return "gone";
  throw new Error(`APNs ${response.status} ${why}`);
}

async function post(env, environment, token, id, payload, background) {
  const headers = {
    authorization: `bearer ${await jwt(env)}`,
    "apns-topic": env.APNS_TOPIC,
    // Apple requires priority 5 for a silent push.
    "apns-push-type": background ? "background" : "alert",
    "apns-priority": background ? "5" : "10",
  };
  // At most 64 bytes; it becomes the notification's identifier on the device.
  if (id && new TextEncoder().encode(id).length <= 64) headers["apns-collapse-id"] = id;
  return fetch(`${HOSTS[environment] ?? HOSTS.production}/3/device/${token}`, {
    method: "POST", headers, body: JSON.stringify(payload),
  });
}

async function reason(response) {
  return response.json().then((body) => body.reason ?? "", () => "");
}

/** The ES256 token APNs takes in place of a certificate, from the .p8 key in APNS_KEY. */
async function jwt(env) {
  if (signed && signed.expiry > Date.now()) return signed.jwt;
  const pem = env.APNS_KEY.replace(/-----[^-]+-----/g, "").replace(/\s/g, "");
  const key = await crypto.subtle.importKey("pkcs8", bytes(pem), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const encode = (object) => base64url(new TextEncoder().encode(JSON.stringify(object)));
  const unsigned = `${encode({ alg: "ES256", kid: env.APNS_KEY_ID })}.${encode({ iss: env.APNS_TEAM_ID, iat: Math.floor(Date.now() / 1000) })}`;
  const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(unsigned));
  signed = { jwt: `${unsigned}.${base64url(new Uint8Array(signature))}`, expiry: Date.now() + 40 * 60 * 1000 };
  return signed.jwt;
}

function bytes(base64) {
  return Uint8Array.from(atob(base64), (character) => character.charCodeAt(0));
}

function base64url(data) {
  return btoa(String.fromCharCode(...data)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
