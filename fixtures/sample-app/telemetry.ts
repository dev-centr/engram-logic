export const emitMetric = (name: string) => {
  let count = 0;
  count++;
  return `${name}:${count}`;
};
