// LoteSmart · Edge Function "crear-usuario"
// Crea la cuenta de Supabase Auth de una persona que un administrador ya dio de
// alta en LoteSmart. Con ella se puede CERRAR el registro público.
//
// Instalación (Supabase → Edge Functions → Deploy a new function → Via Editor):
//   nombre: crear-usuario, pega este archivo y despliega.
// SUPABASE_URL, SUPABASE_ANON_KEY y SUPABASE_SERVICE_ROLE_KEY ya existen en el
// servidor. La clave service_role nunca llega al navegador.

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

const responder = (status: number, cuerpo: unknown) =>
  new Response(JSON.stringify(cuerpo), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return responder(405, { error: 'Método no permitido.' });

  const url = Deno.env.get('SUPABASE_URL')!;
  const anon = Deno.env.get('SUPABASE_ANON_KEY')!;
  const servicio = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
  const token = req.headers.get('Authorization') ?? '';
  const comoQuienLlama = { apikey: anon, Authorization: token, 'Content-Type': 'application/json' };

  // 1. Quien llama debe poder administrar usuarios (lo decide la base de datos).
  const perfilRes = await fetch(`${url}/rest/v1/rpc/mi_perfil`, { method: 'POST', headers: comoQuienLlama, body: '{}' });
  const perfil = await perfilRes.json().catch(() => null);
  if (!perfilRes.ok || !perfil?.activo || !perfil.permisos?.includes('usuarios.administrar')) {
    return responder(403, { error: 'No tienes permiso para administrar usuarios.' });
  }

  const { email, password, nombre } = await req.json().catch(() => ({}));
  const correo = String(email ?? '').trim().toLowerCase();
  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(correo)) return responder(400, { error: 'El correo no es válido.' });
  if (typeof password !== 'string' || password.length < 8) return responder(400, { error: 'La contraseña debe tener al menos 8 caracteres.' });

  // 2. Solo se crean cuentas para altas pendientes de LoteSmart.
  const altaRes = await fetch(`${url}/rest/v1/usuario?select=id_usuario,auth_id&email=eq.${encodeURIComponent(correo)}`, { headers: comoQuienLlama });
  const [alta] = await altaRes.json().catch(() => []);
  if (!alta) return responder(400, { error: 'Primero da de alta a la persona en Usuarios y permisos.' });
  if (alta.auth_id) return responder(409, { error: 'Ya existe una cuenta con ese correo.' });

  // 3. Crea la cuenta ya confirmada.
  const res = await fetch(`${url}/auth/v1/admin/users`, {
    method: 'POST',
    headers: { apikey: servicio, Authorization: `Bearer ${servicio}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      email: correo, password, email_confirm: true,
      user_metadata: { nombre: String(nombre ?? '').slice(0, 80), cambiar_password: true },
    }),
  });
  if (!res.ok) {
    const e = await res.json().catch(() => ({}));
    const ya = /already|exists/i.test(`${e.msg ?? ''} ${e.message ?? ''} ${e.error_code ?? ''}`);
    return responder(ya ? 409 : 400, {
      error: ya
        ? 'Ya existe una cuenta con ese correo en Supabase. Si no está confirmada, bórrala en Authentication → Users y vuelve a dar de alta.'
        : 'Supabase no pudo crear la cuenta.',
    });
  }
  return responder(200, { ok: true });
});
