import { NextResponse } from 'next/server';
import { createClient } from '@/lib/supabase/server';

export async function GET(
  request: Request,
  { params }: { params: { id: string } }
) {
  try {
    const supabase = createClient();

    const selectQuery = `
      *,
      added_by:user_profiles!added_by_user_id(
        id,
        full_name,
        website
      )
    `;

    // First, look up the restaurant using its readable slug.
    let { data, error } = await supabase
      .from('restaurants')
      .select(selectQuery)
      .eq('slug', params.id)
      .eq('visible', true)
      .maybeSingle();

    if (error) throw error;

    // Fall back to UUID lookup for backward compatibility.
    const isUuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(params.id);
    if (!data && isUuid) {
      const result = await supabase
        .from('restaurants')
        .select(selectQuery)
        .eq('id', params.id)
        .eq('visible', true)
        .maybeSingle();

      if (result.error) throw result.error;
      data = result.data;
    }

    return NextResponse.json({ data, error: null });
  } catch (error: any) {
    return NextResponse.json(
      { data: null, error: error.message },
      { status: 500 }
    );
  }
}
