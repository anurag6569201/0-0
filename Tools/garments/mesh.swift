// Writes every triangle of the character to a file: x y z u v and the number of the loose piece it belongs to.
// Used by garments.py.
import SceneKit
let s = try! SCNScene(url: URL(fileURLWithPath: "Pet/Assets.scnassets/character.dae"), options: nil)
var node: SCNNode!; s.rootNode.enumerateHierarchy { n,_ in if n.geometry != nil { node = n } }
let g = node.geometry!
func read(_ src: SCNGeometrySource, _ c: Int) -> [[Float]] { src.data.withUnsafeBytes { p in (0..<src.vectorCount).map { i in (0..<c).map { k in let o = src.dataOffset+i*src.dataStride+k*src.bytesPerComponent; return src.bytesPerComponent==8 ? Float(p.loadUnaligned(fromByteOffset:o,as:Double.self)) : p.loadUnaligned(fromByteOffset:o,as:Float.self) } } } }
let v = read(g.sources(for:.vertex)[0],3), t = read(g.sources(for:.texcoord)[0],2)
let e = g.elements[0]; let raw: [Int] = e.data.withUnsafeBytes { p in (0..<p.count/e.bytesPerIndex).map { e.bytesPerIndex==4 ? Int(p.loadUnaligned(fromByteOffset:$0*4,as:UInt32.self)) : Int(p.loadUnaligned(fromByteOffset:$0*2,as:UInt16.self)) } }
var idx=[Int](); do { var o=e.primitiveCount; for k in 0..<e.primitiveCount { let n=raw[k]; for c in 1..<(n-1) { idx += [raw[o],raw[o+c],raw[o+c+1]] }; o+=n } }
let count = idx.count/3
print("transform", node.worldTransform, "uv sources", g.sources(for:.texcoord).count, "idx bytes", e.bytesPerIndex, "prim", e.primitiveType.rawValue)
var parent = Array(0..<v.count); func f(_ a:Int)->Int { var a=a; while parent[a] != a { parent[a]=parent[parent[a]]; a=parent[a] }; return a }
var seen=[SIMD3<Int32>:Int](); for i in 0..<v.count { let k=SIMD3<Int32>(Int32((v[i][0]*1000).rounded()),Int32((v[i][1]*1000).rounded()),Int32((v[i][2]*1000).rounded())); if let j=seen[k] { parent[f(i)]=f(j) } else { seen[k]=i } }
for k in 0..<count { let a=f(idx[3*k]); parent[f(idx[3*k+1])]=a; parent[f(idx[3*k+2])]=f(a) }
var tri=[Int:[Int]](); for k in 0..<count { tri[f(idx[3*k]),default:[]].append(k) }
let order=tri.sorted{$0.value.count>$1.value.count}
var out="tri,comp"; var comp=[Int](repeating:0,count:count)
for (n,(_,ks)) in order.enumerated() { var lo=[Float](repeating:1e9,count:5),hi=[Float](repeating:-1e9,count:5); for k in ks { comp[k]=n; for c in 0..<3 { let i=idx[3*k+c]; let q=v[i]+t[i]; for d in 0..<5 { lo[d]=min(lo[d],q[d]); hi[d]=max(hi[d],q[d]) } } }
 print(n,ks.count, zip(lo,hi).map{String(format:"%.2f..%.2f",$0,$1)}.joined(separator:"  ")) }
// flat dump for python: x y z u v per corner + comp
var d=Data(); for k in 0..<count { for c in 0..<3 { let i=idx[3*k+c]; for q in v[i]+t[i]+[Float(comp[k])] { withUnsafeBytes(of:q){d.append(contentsOf:$0)} } } }
try! d.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
