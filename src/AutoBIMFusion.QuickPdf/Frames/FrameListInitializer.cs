using Autodesk.AutoCAD.Colors;

namespace AutoBIMFusion.QuickPdf.Frames;

/// <summary>
///     Классифицирует геометрию модели и переносит найденные рамки на непечатаемый слой FRAMELIST.
///     Если задан участок, переносятся только его рамки.
///     Вызывающий код должен удерживать <see cref="Autodesk.AutoCAD.ApplicationServices.DocumentLock"/>.
/// </summary>
internal static class FrameListInitializer
{
    internal const string LayerName = "FRAMELIST";
    private const double CoordinateTolerance = 3;

    internal static IReadOnlyList<DetectedFrame> Load(Database database, FrameWindow? area)
    {
        using Transaction transaction = database.TransactionManager.StartTransaction();
        LayerTable layerTable = (LayerTable)transaction.GetObject(database.LayerTableId, OpenMode.ForRead);
        ObjectId frameLayer = layerTable.Has(LayerName) ? layerTable[LayerName] : ObjectId.Null;
        Dictionary<int, ObjectId> sourceObjects = [];
        IReadOnlyList<FramePath> paths = ReadModelPaths(database, transaction, sourceObjects);
        IReadOnlyList<DetectedFrame> frames = AxisAlignedFrameDetector.Find(paths, CoordinateTolerance);
        if (area is { } window)
        {
            frames = FrameAreaFilter.Intersecting(frames, window);
        }

        if (frames.Count > 0)
        {
            if (frameLayer.IsNull)
            {
                frameLayer = CreateLayer(layerTable, transaction);
            }

            HashSet<int> movedSourceIds = [];
            List<ObjectId> objectsToMove = [];
            foreach (DetectedFrame frame in frames)
            {
                foreach (int sourceId in frame.SourceIds)
                {
                    if (movedSourceIds.Add(sourceId))
                    {
                        objectsToMove.Add(sourceObjects[sourceId]);
                    }
                }
            }

            MoveToLayer(objectsToMove, frameLayer, transaction);
        }

        transaction.Commit();
        return frames;
    }

    private static ObjectId CreateLayer(LayerTable layerTable, Transaction transaction)
    {
        layerTable.UpgradeOpen();
        using LayerTableRecord layer = new()
        {
            Name = LayerName,
            Color = Color.FromColorIndex(ColorMethod.ByAci, 4),
            LineWeight = LineWeight.LineWeight050,
            IsPlottable = false
        };
        ObjectId layerId = layerTable.Add(layer);
        transaction.AddNewlyCreatedDBObject(layer, true);
        return layerId;
    }

    private static IReadOnlyList<FramePath> ReadModelPaths(
        Database database,
        Transaction transaction,
        IDictionary<int, ObjectId> sourceObjects)
    {
        BlockTable blockTable = (BlockTable)transaction.GetObject(database.BlockTableId, OpenMode.ForRead);
        BlockTableRecord modelSpace = (BlockTableRecord)transaction.GetObject(
            blockTable[BlockTableRecord.ModelSpace], OpenMode.ForRead);
        List<FramePath> paths = [];
        foreach (ObjectId objectId in modelSpace)
        {
            Entity? entity = transaction.GetObject(objectId, OpenMode.ForRead, false) as Entity;
            if (entity is null ||
                !TryReadPoints(entity, transaction, out bool closed, out FramePoint[] points))
            {
                continue;
            }

            int sourceId = paths.Count;
            paths.Add(new FramePath(sourceId, closed, points));
            sourceObjects.Add(sourceId, objectId);
        }

        return paths;
    }

    private static bool TryReadPoints(
        Entity entity,
        Transaction transaction,
        out bool closed,
        out FramePoint[] points)
    {
        switch (entity)
        {
            case Line line:
                closed = false;
                points = [ToFramePoint(line.StartPoint), ToFramePoint(line.EndPoint)];
                return SameElevation(line.StartPoint, line.EndPoint);

            case Polyline polyline when HasOnlyLineSegments(polyline):
                int vertexCount = polyline.NumberOfVertices;
                if (vertexCount == 0)
                {
                    break;
                }

                FramePoint[] polyPoints = new FramePoint[vertexCount];
                Point3d firstPolyPoint = polyline.GetPoint3dAt(0);
                double polyElevation = firstPolyPoint.Z;
                polyPoints[0] = ToFramePoint(firstPolyPoint);
                for (int index = 1; index < vertexCount; index++)
                {
                    Point3d vertex = polyline.GetPoint3dAt(index);
                    if (Abs(vertex.Z - polyElevation) > CoordinateTolerance)
                    {
                        closed = false;
                        points = [];
                        return false;
                    }

                    polyPoints[index] = ToFramePoint(vertex);
                }

                closed = polyline.Closed;
                points = polyPoints;
                return true;

            case Polyline2d polyline2d when polyline2d.PolyType == Poly2dType.SimplePoly:
                List<FramePoint> points2d = [];
                double elevation2d = 0;
                bool hasElevation2d = false;
                bool prevHadBulge = false;
                bool hasBulges = false;
                foreach (ObjectId id in polyline2d)
                {
                    if (prevHadBulge)
                    {
                        hasBulges = true;
                        break;
                    }

                    Vertex2d vertex = (Vertex2d)transaction.GetObject(id, OpenMode.ForRead);
                    if (!hasElevation2d)
                    {
                        elevation2d = vertex.Position.Z;
                        hasElevation2d = true;
                    }
                    else if (Abs(vertex.Position.Z - elevation2d) > CoordinateTolerance)
                    {
                        closed = false;
                        points = [];
                        return false;
                    }

                    points2d.Add(ToFramePoint(vertex.Position));
                    prevHadBulge = Abs(vertex.Bulge) > 1e-9;
                }

                if (hasBulges || (polyline2d.Closed && prevHadBulge) || !hasElevation2d)
                {
                    break;
                }

                closed = polyline2d.Closed;
                points = [.. points2d];
                return true;

            case Polyline3d polyline3d when polyline3d.PolyType == Poly3dType.SimplePoly:
                List<FramePoint> points3d = [];
                double elevation3d = 0;
                bool hasElevation3d = false;
                foreach (ObjectId id in polyline3d)
                {
                    Point3d position = ((PolylineVertex3d)transaction.GetObject(id, OpenMode.ForRead)).Position;
                    if (!hasElevation3d)
                    {
                        elevation3d = position.Z;
                        hasElevation3d = true;
                    }
                    else if (Abs(position.Z - elevation3d) > CoordinateTolerance)
                    {
                        closed = false;
                        points = [];
                        return false;
                    }

                    points3d.Add(ToFramePoint(position));
                }

                if (!hasElevation3d)
                {
                    break;
                }

                closed = polyline3d.Closed;
                points = [.. points3d];
                return true;
        }

        closed = false;
        points = [];
        return false;
    }

    private static bool HasOnlyLineSegments(Polyline polyline)
    {
        int segmentCount = polyline.Closed ? polyline.NumberOfVertices : polyline.NumberOfVertices - 1;
        for (int index = 0; index < segmentCount; index++)
        {
            SegmentType segmentType = polyline.GetSegmentType(index);
            if (segmentType is not SegmentType.Line and not SegmentType.Coincident)
            {
                return false;
            }
        }

        return true;
    }

    private static bool SameElevation(Point3d first, Point3d second)
    {
        return Abs(first.Z - second.Z) <= CoordinateTolerance;
    }

    private static FramePoint ToFramePoint(Point3d point)
    {
        return new FramePoint(point.X, point.Y);
    }

    private static void MoveToLayer(
        IEnumerable<ObjectId> objectIds,
        ObjectId targetLayerId,
        Transaction transaction)
    {
        Dictionary<ObjectId, LayerTableRecord> unlockedLayers = [];
        foreach (ObjectId objectId in objectIds)
        {
            Entity entity = (Entity)transaction.GetObject(objectId, OpenMode.ForRead);
            if (entity.LayerId == targetLayerId)
            {
                continue;
            }

            LayerTableRecord sourceLayer = (LayerTableRecord)transaction.GetObject(entity.LayerId, OpenMode.ForRead);
            if (sourceLayer.IsLocked && !unlockedLayers.ContainsKey(sourceLayer.ObjectId))
            {
                sourceLayer.UpgradeOpen();
                sourceLayer.IsLocked = false;
                unlockedLayers.Add(sourceLayer.ObjectId, sourceLayer);
            }

            entity.UpgradeOpen();
            entity.LayerId = targetLayerId;
            entity.ColorIndex = 256;
            entity.LineWeight = LineWeight.ByLayer;
        }

        foreach (LayerTableRecord layer in unlockedLayers.Values)
        {
            layer.IsLocked = true;
        }
    }
}
