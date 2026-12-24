// Load in request scope: MoonBit's runtime may initialize platform resources.
export type SignInLookup = () => Promise<{ id: string; name: string } | null>;
export async function respondToApiRequest(
  request: Request, db: D1Database, signIn: SignInLookup, siteOrigin: string,
): Promise<Response> {
  const { respond_to_api_request } = await import(
    "../../../_build/js/release/build/dowdiness/loomark/server/api/api.js"
  );
  return respond_to_api_request(request, db, signIn, siteOrigin);
}
