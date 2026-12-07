import { test } from "vitest";
import { appendFileSync } from "node:fs";
import { FlowsMapperImpl, SubscriptionMapperImpl, defaultSubscriptionDTO } from "./subscription";
test("round trip of a stored ipv4FrameRouteList through mapFromSubscription -> mapFromDto", ({ expect }) => {
  const m = new SubscriptionMapperImpl(new FlowsMapperImpl());
  const stored: any = m.mapFromDto(defaultSubscriptionDTO());
  const dnn = stored.SessionManagementSubscriptionData[0].dnnConfigurations["internet"];
  dnn.ipv4FrameRouteList = [{ ipv4Mask: "192.168.10.0/24" }];   // as written by mongosh / the API
  const resaved: any = m.mapFromDto(m.mapFromSubscription(stored));
  const after = resaved.SessionManagementSubscriptionData[0].dnnConfigurations["internet"].ipv4FrameRouteList;
  appendFileSync(process.env.RT_OUT!, "ROUNDTRIP before=" + JSON.stringify(dnn.ipv4FrameRouteList) + " after=" + JSON.stringify(after ?? null) + "\n");
  expect(true).toBe(true);
});
