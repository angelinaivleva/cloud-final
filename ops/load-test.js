// k6 load test for the variant traffic_pattern = spiky:
// short bursts to ~10x the base load, separated by quiet periods.
//   k6 run -e URL=https://<alb> ops/load-test.js   (or ops/load-test.sh)
import http from "k6/http";
import { check, sleep } from "k6";

export const options = {
  insecureSkipTLSVerify: true, // self-signed ALB certificate unless a domain is used
  scenarios: {
    spiky: {
      executor: "ramping-arrival-rate",
      startRate: 5,
      timeUnit: "1s",
      preAllocatedVUs: 50,
      maxVUs: 300,
      stages: [
        { duration: "2m", target: 5 },    // base
        { duration: "15s", target: 150 }, // spike 1
        { duration: "3m", target: 150 },
        { duration: "15s", target: 5 },
        { duration: "4m", target: 5 },    // quiet: HPA scales down slowly (5 min window)
        { duration: "15s", target: 250 }, // spike 2, bigger
        { duration: "3m", target: 250 },
        { duration: "30s", target: 0 },
      ],
    },
  },
  thresholds: {
    http_req_failed: ["rate<0.02"],
    http_req_duration: ["p(95)<800"],
  },
};

const URL = __ENV.URL;

export default function () {
  if (Math.random() < 0.2) {
    const r = http.post(`${URL}/api/items`, JSON.stringify({ title: `ticket ${Date.now()}`, description: "printer on fire" }), {
      headers: { "content-type": "application/json" },
    });
    check(r, { "created 201": (x) => x.status === 201 });
  } else {
    const r = http.get(`${URL}/api/items?limit=20`);
    check(r, { "list 200": (x) => x.status === 200 });
  }
  sleep(0.1);
}
