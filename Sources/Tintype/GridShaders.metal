#include <metal_stdlib>
using namespace metal;

struct CellInstance {
    float2 origin;
    float size;
    int sliceIndex;
    uint flags;
    uint padding;
};

struct ViewportUniforms {
    float2 viewportSize;
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
    float cellSize;
    int sliceIndex [[flat]];
    uint flags [[flat]];
};

static float segmentDistance(float2 point, float2 startPoint, float2 endPoint) {
    float2 segment = endPoint - startPoint;
    float projection = clamp(dot(point - startPoint, segment) / dot(segment, segment), 0.0, 1.0);
    return length(point - (startPoint + segment * projection));
}

vertex VertexOut gridVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    constant CellInstance *instances [[buffer(0)]],
    constant ViewportUniforms &uniforms [[buffer(1)]]
) {
    CellInstance cell = instances[instanceID];
    float2 unitCorner = float2(float(vertexID & 1u), float((vertexID >> 1u) & 1u));
    float2 pointPosition = cell.origin + unitCorner * cell.size;
    float2 normalized = pointPosition / uniforms.viewportSize;
    float2 clipPosition = float2(normalized.x * 2.0 - 1.0, 1.0 - normalized.y * 2.0);

    VertexOut out;
    out.position = float4(clipPosition, 0.0, 1.0);
    out.uv = unitCorner;
    out.cellSize = cell.size;
    out.sliceIndex = cell.sliceIndex;
    out.flags = cell.flags;
    return out;
}

fragment float4 gridFragment(
    VertexOut in [[stage_in]],
    texture2d_array<float> tileTextures [[texture(0)]]
) {
    constexpr sampler tileSampler(coord::normalized, address::clamp_to_edge, filter::linear);

    float3 color;
    if (in.sliceIndex < 0) {
        color = float3(0.16, 0.16, 0.18);
    } else {
        color = tileTextures.sample(tileSampler, in.uv, uint(in.sliceIndex)).rgb;
    }

    if ((in.flags & 1u) != 0u) {
        color = mix(color * 0.88, float3(1.0), 0.14);

        float2 localPoint = in.uv * in.cellSize;
        float antiAliasWidth = clamp(fwidth(localPoint.x), 0.25, 1.5);
        float3 badgeBlue = float3(0.04, 0.52, 1.0);

        if (in.cellSize >= 44.0) {
            const float outerRadius = 11.0;
            const float innerRadius = 9.5;
            const float margin = 6.0;
            float2 badgeCenter = float2(in.cellSize - margin - outerRadius);
            float2 badgeOffset = localPoint - badgeCenter;
            float radialDistance = length(badgeOffset);

            float outerAlpha = 1.0 - smoothstep(
                outerRadius - antiAliasWidth * 0.5,
                outerRadius + antiAliasWidth * 0.5,
                radialDistance
            );
            if (outerAlpha > 0.0) {
                float innerAlpha = 1.0 - smoothstep(
                    innerRadius - antiAliasWidth * 0.5,
                    innerRadius + antiAliasWidth * 0.5,
                    radialDistance
                );
                float checkDistance = min(
                    segmentDistance(badgeOffset, float2(-4.2, 0.3), float2(-1.2, 3.4)),
                    segmentDistance(badgeOffset, float2(-1.2, 3.4), float2(4.5, -2.8))
                );
                float checkAlpha = 1.0 - smoothstep(
                    1.1 - antiAliasWidth * 0.5,
                    1.1 + antiAliasWidth * 0.5,
                    checkDistance
                );

                float3 badgeColor = mix(float3(1.0), badgeBlue, innerAlpha);
                badgeColor = mix(badgeColor, float3(1.0), checkAlpha * innerAlpha);
                color = mix(color, badgeColor, outerAlpha);
            }
        } else {
            float edgeDistance = min(
                min(localPoint.x, in.cellSize - localPoint.x),
                min(localPoint.y, in.cellSize - localPoint.y)
            );
            float borderAlpha = 1.0 - smoothstep(
                2.5 - antiAliasWidth * 0.5,
                2.5 + antiAliasWidth * 0.5,
                edgeDistance
            );
            color = mix(color, badgeBlue, borderAlpha);
        }
    }

    if ((in.flags & 2u) != 0u) {
        color *= 0.75;
    }

    return float4(color, 1.0);
}
