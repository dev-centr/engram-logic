import { emitMetric } from "./telemetry";

export class BaseDispatcher {
  dispatched = 0;
}

export class RequestDispatcher extends BaseDispatcher {
  dispatch(userId: string): boolean {
    this.dispatched++;
    emitMetric("dispatch");
    return userId.length > 0;
  }
}

export const routeRequest = (userId: string) => {
  const d = new RequestDispatcher();
  return d.dispatch(userId);
};
